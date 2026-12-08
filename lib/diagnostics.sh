#!/usr/bin/env bash

[[ -n "${_DIAG_SH_LOADED:-}" ]] && return 0
_DIAG_SH_LOADED=1

_diag_header() {
    echo
    printf '%s== %s ==%s\n' "$BOLD" "$1" "$NC"
}

_diag_yes() { printf '  %s[+]%s %s\n' "$GREEN" "$NC" "$*"; }
_diag_no()  { printf '  %s[-]%s %s\n' "$RED" "$NC" "$*"; }
_diag_warn(){ printf '  %s[!]%s %s\n' "$YELLOW" "$NC" "$*"; }

diagnostics() {
    local problems=0

    _diag_header "Система"
    echo "  ОС:        $(uname -srm 2>/dev/null || uname -a)"
    echo "  Bash:      ${BASH_VERSION}"
    echo "  Пользователь: $(id -un 2>/dev/null || echo '?') (uid=$EUID)"
    echo "  Проект:    $ROOT"
    echo "  Версия:    $ZAPRET_VERSION (nfqws $UPSTREAM_NFQWS_VERSION)"

    _diag_header "Права и окружение"
    if is_root; then
        _diag_yes "запуск от root"
    else
        _diag_warn "не root — часть проверок (nft, ipset, hosts) будет недоступна"
    fi
    if [[ -f "$CONF_FILE" ]]; then
        _diag_yes "конфигурация: $CONF_FILE"
    else
        _diag_warn "conf.env отсутствует, используются значения по умолчанию"
    fi

    _diag_header "nfqws"
    local bin
    if bin="$(find_nfqws 2>/dev/null)"; then
        _diag_yes "бинарник: $bin"
        local ver
        ver="$("$bin" --version 2>&1 | head -n1)"
        [[ -n "$ver" ]] && echo "         $ver"
        if [[ -x "$bin" ]]; then
            _diag_yes "права на выполнение есть"
        else
            _diag_no "нет права на выполнение (chmod +x \"$bin\")"
            ((problems++))
        fi
    else
        _diag_no "nfqws не найден в $BIN"
        ((problems++))
    fi

    _diag_header "Firewall / NFQUEUE"
    if have nft; then
        _diag_yes "nftables: $(nft --version 2>/dev/null | head -n1)"
    else
        _diag_warn "nft не найден"
    fi
    if have iptables; then
        _diag_yes "iptables: $(iptables --version 2>/dev/null | head -n1)"
    else
        _diag_warn "iptables не найден"
    fi

    if [[ -e /proc/net/netfilter/nfnetlink_queue ]]; then
        _diag_yes "модуль nfnetlink_queue загружен"
    elif have lsmod && lsmod 2>/dev/null | grep -q '^nfnetlink_queue'; then
        _diag_yes "модуль nfnetlink_queue загружен"
    else
        _diag_warn "nfnetlink_queue не виден (обычно загружается при старте nfqws)"
    fi

    if have sysctl; then
        local checksum
        checksum="$(sysctl -n net.netfilter.nf_conntrack_checksum 2>/dev/null || true)"
        if [[ "$checksum" == "1" ]]; then
            _diag_warn "net.netfilter.nf_conntrack_checksum=1 — может ломать desync."
            echo "         Рекомендуется: sysctl -w net.netfilter.nf_conntrack_checksum=0"
        elif [[ -n "$checksum" ]]; then
            _diag_yes "net.netfilter.nf_conntrack_checksum=$checksum"
        fi
    fi

    if is_root; then
        if firewall_status >/dev/null 2>&1; then
            _diag_yes "правила zapret активны"
            firewall_status 2>/dev/null | head -n 15 | sed 's/^/         /'
        else
            _diag_warn "правила zapret не активны (сервис остановлен?)"
        fi
    fi

    _diag_header "Процесс и стратегия"
    local pid
    pid="$(current_pid)"
    if is_running; then
        _diag_yes "nfqws запущен${pid:+, PID $pid}"
    else
        _diag_warn "nfqws не запущен"
    fi
    local cur
    cur="$(current_strategy_name)"
    [[ -n "$cur" ]] && echo "  текущая стратегия: $cur"
    echo "  стратегия в conf: ${strategy:-?}"
    echo "  game filter:      $(game_filter_mode)"
    echo "  ipset:            $(ipset_mode_status 2>/dev/null || echo "${ipset_mode:-?}")"

    _diag_header "DNS"
    if have getent; then
        local h
        for h in dns.google www.youtube.com discord.com; do
            if getent hosts "$h" >/dev/null 2>&1; then
                _diag_yes "$h резолвится"
            else
                _diag_no "$h не резолвится"
                ((problems++))
            fi
        done
    else
        _diag_warn "getent не найден"
    fi
    echo "  ${YELLOW}Важно:${NC} для обхода блокировок DNS используйте DoH/DoT (см. README)."

    _diag_header "HTTP-доступность"
    if have curl; then
        local urls=("https://www.youtube.com" "https://discord.com" "https://www.google.com")
        local u code
        for u in "${urls[@]}"; do
            code="$(curl -s -o /dev/null -L --connect-timeout 4 --max-time 8 -w '%{http_code}' "$u" 2>/dev/null)"
            if [[ "$code" =~ ^[23] ]]; then
                _diag_yes "$u -> HTTP $code"
            elif [[ "$code" == "000" ]]; then
                _diag_no "$u -> нет соединения"
                ((problems++))
            else
                _diag_warn "$u -> HTTP $code"
            fi
        done
        if curl --version 2>/dev/null | grep -qi HTTP3; then
            _diag_yes "curl поддерживает HTTP3 (можно тестировать QUIC)"
        else
            _diag_warn "curl не поддерживает HTTP3 — QUIC-тесты недоступны"
        fi
    else
        _diag_no "curl не найден (тесты и обновления недоступны)"
        ((problems++))
    fi

    _diag_header "Списки и hosts"
    local f n
    for f in list-general.txt list-google.txt list-exclude.txt ipset-exclude.txt; do
        if [[ -s "$LISTS/$f" ]]; then
            n="$(grep -cvE '^[[:space:]]*(#|$)' "$LISTS/$f" 2>/dev/null)" || n=0
            _diag_yes "$f ($n строк)"
        else
            _diag_warn "$f отсутствует или пуст"
        fi
    done
    if grep -qF "$HOSTS_MARK_BEGIN" /etc/hosts 2>/dev/null; then
        _diag_yes "блок hosts применён в /etc/hosts"
    else
        _diag_warn "блок hosts не применён (./zapret.sh hosts update)"
    fi

    _diag_header "Сервис"
    if have systemctl; then
        if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
            _diag_yes "systemd-сервис $SERVICE_NAME активен"
        elif [[ -f "/etc/systemd/system/$SERVICE_NAME.service" ]]; then
            _diag_warn "systemd-сервис установлен, но не активен"
        else
            _diag_warn "systemd-сервис не установлен"
        fi
    else
        _diag_warn "systemd не найден"
    fi

    _diag_header "Лог nfqws (последние строки)"
    if [[ -s "$LOGFILE" ]]; then
        tail -n 15 "$LOGFILE" | sed 's/^/  /'
    else
        echo "  лог пуст или ещё не создан"
    fi

    echo
    if [[ "$problems" -eq 0 ]]; then
        ok "Явных проблем не найдено."
    else
        warn "Найдено проблем: $problems. Смотрите рекомендации выше и README."
    fi
    echo "Если nfqws не стартует — проверьте: $LOGFILE"
    echo "Быстрый тест стратегии: ./zapret.sh test general"
    return 0
}
