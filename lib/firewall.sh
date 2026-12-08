#!/usr/bin/env bash

[[ -n "${_FIREWALL_SH_LOADED:-}" ]] && return 0
_FIREWALL_SH_LOADED=1

NFT_TABLE_NAME="zapret_unix"
NFT_CHAIN_POST="post"
NFT_CHAIN_PRE="pre"
IPT_CHAIN="ZAPRET_LINUX"
IPT_CHAIN_REPLY="ZAPRET_LINUX_REPLY"
IPT_TABLE="mangle"

sanitize_ports() {
    local p="${1:-}"
    p="${p//[[:space:]]/}"
    p="${p#,}"
    p="${p%,}"
    while [[ "$p" == *",,"* ]]; do
        p="${p//,,/,}"
    done
    printf '%s' "$p"
}

validate_ports() {
    local p="$1" part a b
    [[ -z "$p" ]] && return 0
    [[ "$p" =~ ^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$ ]] || return 1
    local IFS=,
    for part in $p; do
        a="${part%%-*}"
        a=$((10#$a))
        [[ "$a" -ge 1 && "$a" -le 65535 ]] || return 1
        if [[ "$part" == *-* ]]; then
            b="${part#*-}"
            b=$((10#$b))
            [[ "$b" -ge 1 && "$b" -le 65535 && "$a" -le "$b" ]] || return 1
        fi
    done
    return 0
}

detect_firewall_backend() {
    case "${firewall_backend:-auto}" in
        nftables|nft)
            have nft || die "Выбран backend nftables, но команда nft не найдена."
            echo nftables
            ;;
        iptables)
            have iptables || die "Выбран backend iptables, но команда iptables не найдена."
            echo iptables
            ;;
        auto|"")
            if have nft; then
                echo nftables
            elif have iptables; then
                echo iptables
            else
                die "Не найден ни nft, ни iptables. Установите nftables."
            fi
            ;;
        *)
            die "Неизвестный firewall_backend='${firewall_backend}'. Допустимо: auto, nftables, iptables."
            ;;
    esac
}

load_kernel_modules() {
    have modprobe || return 0
    modprobe nfnetlink_queue 2>/dev/null || true
    modprobe nf_conntrack 2>/dev/null || true
    modprobe xt_connbytes 2>/dev/null || true
    modprobe nft_ct 2>/dev/null || true
    return 0
}

_nft_apply() {
    local tcp="$1" udp="$2" iface="$3"
    local oif="" iif=""

    if [[ -n "$iface" && "$iface" != "any" ]]; then
        oif="oifname \"$iface\""
        iif="iifname \"$iface\""
    fi

    nft delete table inet "$NFT_TABLE_NAME" 2>/dev/null || true

    {
        printf 'table inet %s {\n' "$NFT_TABLE_NAME"
        printf '    chain %s {\n' "$NFT_CHAIN_POST"
        printf '        type filter hook postrouting priority mangle; policy accept;\n'
        printf '        oifname "lo" return\n'
        if [[ -n "$tcp" ]]; then
            printf '        %smeta mark and %s == 0 tcp dport { %s } ct original packets 1-6 queue num %s bypass comment "zapret-linux tcp"\n' \
                "${oif:+$oif }" "$FWMARK" "$tcp" "$QNUM"
        fi
        if [[ -n "$udp" ]]; then
            printf '        %smeta mark and %s == 0 udp dport { %s } ct original packets 1-6 queue num %s bypass comment "zapret-linux udp"\n' \
                "${oif:+$oif }" "$FWMARK" "$udp" "$QNUM"
        fi
        printf '    }\n'
        printf '    chain %s {\n' "$NFT_CHAIN_PRE"
        printf '        type filter hook prerouting priority filter; policy accept;\n'
        printf '        iifname "lo" return\n'
        if [[ -n "$tcp" ]]; then
            printf '        %smeta mark and %s == 0 tcp sport { %s } ct reply packets 1-3 queue num %s bypass comment "zapret-linux reply"\n' \
                "${iif:+$iif }" "$FWMARK" "$tcp" "$QNUM"
        fi
        printf '    }\n'
        printf '}\n'
    } | nft -f -
}

_ipt_ports() {
    local p="$1"
    printf '%s' "${p//-/:}"
}

_ipt_cleanup() {
    local cmd
    for cmd in iptables ip6tables; do
        have "$cmd" || continue
        "$cmd" -w 5 -t "$IPT_TABLE" -D POSTROUTING -j "$IPT_CHAIN" 2>/dev/null || true
        "$cmd" -w 5 -t "$IPT_TABLE" -F "$IPT_CHAIN" 2>/dev/null || true
        "$cmd" -w 5 -t "$IPT_TABLE" -X "$IPT_CHAIN" 2>/dev/null || true
        "$cmd" -w 5 -t "$IPT_TABLE" -D PREROUTING -j "$IPT_CHAIN_REPLY" 2>/dev/null || true
        "$cmd" -w 5 -t "$IPT_TABLE" -F "$IPT_CHAIN_REPLY" 2>/dev/null || true
        "$cmd" -w 5 -t "$IPT_TABLE" -X "$IPT_CHAIN_REPLY" 2>/dev/null || true
    done
}

_ipt_apply_one() {
    local cmd="$1" tcp_i="$2" udp_i="$3" oif="$4" iif="$5"

    "$cmd" -w 5 -t "$IPT_TABLE" -N "$IPT_CHAIN" || return 1
    "$cmd" -w 5 -t "$IPT_TABLE" -A POSTROUTING -j "$IPT_CHAIN" || return 1

    if [[ -n "$tcp_i" ]]; then
        "$cmd" -w 5 -t "$IPT_TABLE" -A "$IPT_CHAIN" $oif \
            -p tcp -m multiport --dports "$tcp_i" \
            -m connbytes --connbytes-dir=original --connbytes-mode=packets --connbytes 1:6 \
            -m mark ! --mark "$FWMARK/$FWMARK" \
            -j NFQUEUE --queue-num "$QNUM" --queue-bypass || return 1
    fi

    if [[ -n "$udp_i" ]]; then
        "$cmd" -w 5 -t "$IPT_TABLE" -A "$IPT_CHAIN" $oif \
            -p udp -m multiport --dports "$udp_i" \
            -m connbytes --connbytes-dir=original --connbytes-mode=packets --connbytes 1:6 \
            -m mark ! --mark "$FWMARK/$FWMARK" \
            -j NFQUEUE --queue-num "$QNUM" --queue-bypass || return 1
    fi

    if [[ -n "$tcp_i" ]]; then
        "$cmd" -w 5 -t "$IPT_TABLE" -N "$IPT_CHAIN_REPLY" || return 1
        "$cmd" -w 5 -t "$IPT_TABLE" -A PREROUTING -j "$IPT_CHAIN_REPLY" || return 1
        "$cmd" -w 5 -t "$IPT_TABLE" -A "$IPT_CHAIN_REPLY" $iif \
            -p tcp -m multiport --sports "$tcp_i" \
            -m connbytes --connbytes-dir=reply --connbytes-mode=packets --connbytes 1:3 \
            -m mark ! --mark "$FWMARK/$FWMARK" \
            -j NFQUEUE --queue-num "$QNUM" --queue-bypass || return 1
    fi
    return 0
}

_ipt_apply() {
    local tcp="$1" udp="$2" iface="$3"
    local tcp_i udp_i oif="" iif=""
    tcp_i="$(_ipt_ports "$tcp")"
    udp_i="$(_ipt_ports "$udp")"

    if [[ -n "$iface" && "$iface" != "any" ]]; then
        oif="-o $iface"
        iif="-i $iface"
    fi

    _ipt_cleanup

    local cmd
    for cmd in iptables ip6tables; do
        have "$cmd" || continue
        if ! _ipt_apply_one "$cmd" "$tcp_i" "$udp_i" "$oif" "$iif"; then
            if [[ "$cmd" == "ip6tables" ]]; then
                warn "Не удалось применить правила IPv6; IPv4 настроен."
                continue
            fi
            return 1
        fi
    done
    return 0
}

firewall_setup() {
    local tcp udp iface backend
    tcp="$(sanitize_ports "${1:-}")"
    udp="$(sanitize_ports "${2:-}")"
    iface="${3:-any}"

    if ! validate_ports "$tcp"; then
        die "Некорректный список TCP-портов: '$tcp'"
    fi
    if ! validate_ports "$udp"; then
        die "Некорректный список UDP-портов: '$udp'"
    fi

    if have iptables; then
        _ipt_cleanup
    fi
    if have nft; then
        nft delete table inet "$NFT_TABLE_NAME" 2>/dev/null || true
    fi

    load_kernel_modules
    backend="$(detect_firewall_backend)"
    debug_log "Firewall backend: $backend, tcp=[$tcp], udp=[$udp], iface=$iface"

    if [[ "$backend" == "nftables" ]]; then
        if _nft_apply "$tcp" "$udp" "$iface"; then
            return 0
        fi
        if [[ "${firewall_backend:-auto}" == "auto" ]] && have iptables; then
            warn "nftables не применился, пробую iptables..."
            if _ipt_apply "$tcp" "$udp" "$iface"; then
                return 0
            fi
        fi
        return 1
    fi

    if _ipt_apply "$tcp" "$udp" "$iface"; then
        return 0
    fi
    return 1
}

firewall_clear() {
    local quiet="${1:-}"
    if have nft; then
        nft delete table inet "$NFT_TABLE_NAME" 2>/dev/null || true
    fi
    if have iptables; then
        _ipt_cleanup
    fi
    [[ "$quiet" == "quiet" ]] || debug_log "Правила firewall удалены."
    return 0
}

firewall_status() {
    if have nft && nft list table inet "$NFT_TABLE_NAME" >/dev/null 2>&1; then
        echo "nftables: таблица inet $NFT_TABLE_NAME активна"
        nft list table inet "$NFT_TABLE_NAME" 2>/dev/null | sed 's/^/  /'
        return 0
    fi
    if have iptables && iptables -w 5 -t "$IPT_TABLE" -S "$IPT_CHAIN" >/dev/null 2>&1; then
        echo "iptables: цепочка $IPT_TABLE/$IPT_CHAIN активна"
        iptables -w 5 -t "$IPT_TABLE" -S "$IPT_CHAIN" 2>/dev/null | sed 's/^/  /'
        iptables -w 5 -t "$IPT_TABLE" -S "$IPT_CHAIN_REPLY" 2>/dev/null | sed 's/^/  /'
        return 0
    fi
    echo "Правила zapret не найдены (firewall не настроен)."
    return 1
}
