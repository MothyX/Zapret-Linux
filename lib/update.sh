#!/usr/bin/env bash

[[ -n "${_UPDATE_SH_LOADED:-}" ]] && return 0
_UPDATE_SH_LOADED=1

FLOWSEAL_RAW="${FLOWSEAL_RAW:-https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/main}"
HOSTS_MARK_BEGIN="# >>> zapret-discord-youtube hosts >>>"
HOSTS_MARK_END="# <<< zapret-discord-youtube hosts <<<"

_download() {
    local url="$1" dest="$2"
    local tmp dir
    dir="$(dirname -- "$dest")"
    if [[ -L "$dir" || -L "$dest" || -d "$dest" ]]; then
        err "Отказ: небезопасный путь для загрузки: $dest"
        return 1
    fi
    tmp="$(mktemp)" || return 1

    if ! curl -fsSL --connect-timeout 10 --max-time 120 --retry 2 "$url" -o "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    if [[ ! -s "$tmp" ]]; then
        rm -f "$tmp"
        return 1
    fi
    chmod 644 "$tmp" 2>/dev/null || true
    mv -f "$tmp" "$dest" || { rm -f "$tmp"; return 1; }
    data_chown "$dest" 2>/dev/null || true
    return 0
}

ensure_ipset_full() {
    local full="$LISTS/ipset-all.txt.full"
    local active="$LISTS/ipset-all.txt"

    if [[ -L "$full" || -L "$active" ]]; then
        err "Отказ: ipset-файл — символическая ссылка."
        return 1
    fi
    if [[ -s "$full" ]]; then
        return 0
    fi

    if [[ -f "$active" ]] && grep -qvE '^[[:space:]]*(#|$)' "$active" 2>/dev/null; then
        cp --remove-destination "$active" "$full"
        return 0
    fi

    info "Скачиваю полный ipset-список..."
    if _download "$FLOWSEAL_RAW/.service/ipset-service.txt" "$full"; then
        return 0
    fi
    warn "Не удалось скачать ipset-список. Режимы ipset будут недоступны."
    return 1
}

ipset_mode_status() {
    local full="$LISTS/ipset-all.txt.full"
    local active="$LISTS/ipset-all.txt"

    if [[ ! -f "$active" ]]; then
        echo "none"
        return 0
    fi
    if [[ -s "$full" ]] && cmp -s "$full" "$active"; then
        echo "loaded"
        return 0
    fi
    if grep -qE '^#[[:space:]]*Режим ipset:[[:space:]]*none\.' "$active" 2>/dev/null; then
        echo "none"
        return 0
    fi
    if grep -qE '^#[[:space:]]*Режим ipset:[[:space:]]*any\.' "$active" 2>/dev/null; then
        echo "any"
        return 0
    fi
    if ! grep -qvE '^[[:space:]]*(#|$)' "$active" 2>/dev/null; then
        echo "none"
        return 0
    fi
    echo "none"
}

ipset_set_mode() {
    local mode="${1:-}"
    local full="$LISTS/ipset-all.txt.full"
    local active="$LISTS/ipset-all.txt"

    case "$mode" in
        loaded|none|any) ;;
        *) die "Режим ipset: loaded | none | any" ;;
    esac

    if [[ -L "$full" || -L "$active" ]]; then
        die "Отказ: ipset-файл — символическая ссылка."
    fi

    case "$mode" in
        loaded)
            ensure_ipset_full >/dev/null 2>&1 || true
            [[ -s "$full" ]] || die "Нет полного ipset-списка. Запустите: ./zapret.sh update-lists"
            cp --remove-destination "$full" "$active" || die "Не удалось обновить $active"
            data_chown "$active"
            ;;
        none)
            cat > "$active" <<'EOF' || die "Не удалось записать $active"
# Режим ipset: none.
EOF
            data_chown "$active"
            ;;
        any)
            cat > "$active" <<'EOF' || die "Не удалось записать $active"
# Режим ipset: any.
EOF
            data_chown "$active"
            ;;
    esac

    ipset_mode="$mode"
    save_config
    ok "Режим ipset: $mode"
    if is_running; then
        warn "Изменения вступят в силу после перезапуска (./zapret.sh restart)."
    fi
}

ipset_status() {
    local mode
    mode="$(ipset_mode_status)"
    case "$mode" in
        loaded) ok "ipset: loaded (полный список)" ;;
        none)   info "ipset: none (только hostlist)" ;;
        any)    info "ipset: any (весь трафик)" ;;
    esac
    local count=0
    if [[ -f "$LISTS/ipset-all.txt" ]]; then
        count="$(grep -cvE '^[[:space:]]*(#|$)' "$LISTS/ipset-all.txt" 2>/dev/null)" || count=0
    fi
    echo "  подсетей в активном файле: $count"
    echo "  полный список: $LISTS/ipset-all.txt.full"
}

update_lists() {
    local failed=0

    info "Обновляю списки Flowseal..."
    local pair remote local_file
    for pair in \
        "lists/list-general.txt:list-general.txt" \
        "lists/list-google.txt:list-google.txt" \
        "lists/list-exclude.txt:list-exclude.txt" \
        "lists/ipset-exclude.txt:ipset-exclude.txt"
    do
        remote="${pair%%:*}"
        local_file="${pair##*:}"
        if _download "$FLOWSEAL_RAW/$remote" "$LISTS/$local_file"; then
            ok "  $local_file"
        else
            err "  не удалось обновить $local_file"
            failed=1
        fi
    done

    if ensure_ipset_full; then
        local full="$LISTS/ipset-all.txt.full"
        local mode_before
        mode_before="${ipset_mode:-$(ipset_mode_status)}"
        if _download "$FLOWSEAL_RAW/.service/ipset-service.txt" "$full"; then
            ok "  ipset-all.txt.full"
            if [[ "$mode_before" == "loaded" && ! -L "$LISTS/ipset-all.txt" ]]; then
                cp --remove-destination "$full" "$LISTS/ipset-all.txt" || failed=1
                data_chown "$LISTS/ipset-all.txt"
                ok "  ipset-all.txt (режим loaded)"
            fi
        else
            err "  не удалось обновить ipset-service.txt"
            failed=1
        fi
    else
        err "  не удалось получить полный ipset-список"
        failed=1
    fi

    if _download "$FLOWSEAL_RAW/.service/hosts" "$UTILS_DIR/hosts.txt"; then
        ok "  utils/hosts.txt (применить: ./zapret.sh hosts update)"
    else
        err "  не удалось обновить hosts"
        failed=1
    fi

    if declare -F services_sync >/dev/null 2>&1; then
        services_sync quiet >/dev/null 2>&1 || true
    fi

    if [[ "$failed" -eq 0 ]]; then
        ok "Списки обновлены."
    else
        warn "Часть файлов обновить не удалось."
    fi
    return "$failed"
}

_hosts_filter() {
    grep -E '^[[:space:]]*[0-9a-fA-F:.]+[[:space:]]+[^[:space:]]+' || true
}

hosts_apply() {
    require_root
    local src="$UTILS_DIR/hosts.txt"

    if [[ -L "$src" ]]; then
        die "Отказ: $src — символическая ссылка."
    fi
    if [[ ! -s "$src" ]]; then
        info "Файл hosts.txt отсутствует, скачиваю..."
        _download "$FLOWSEAL_RAW/.service/hosts" "$src" || die "Не удалось скачать hosts."
    fi

    local tmp
    tmp="$(mktemp /etc/.hosts.zapret.XXXXXX)" || die "Не удалось создать временный файл в /etc."
    if grep -qF "$HOSTS_MARK_BEGIN" /etc/hosts 2>/dev/null && \
       ! grep -qF "$HOSTS_MARK_END" /etc/hosts 2>/dev/null; then
        rm -f "$tmp"
        die "В /etc/hosts найден BEGIN без END — исправьте файл вручную."
    fi
    if ! awk -v b="$HOSTS_MARK_BEGIN" -v e="$HOSTS_MARK_END" '
        $0==b {skip=1; next}
        $0==e {skip=0; next}
        !skip {print}
    ' /etc/hosts > "$tmp"; then
        rm -f "$tmp"
        die "Не удалось прочитать /etc/hosts."
    fi

    {
        echo "$HOSTS_MARK_BEGIN"
        echo "# Обновлено: $(date '+%Y-%m-%d %H:%M:%S')"
        _hosts_filter < "$src"
        echo "$HOSTS_MARK_END"
    } >> "$tmp" || { rm -f "$tmp"; die "Не удалось подготовить /etc/hosts."; }

    chmod 644 "$tmp" 2>/dev/null || true
    [[ -e /etc/hosts.zapret.bak ]] || cp -f /etc/hosts /etc/hosts.zapret.bak 2>/dev/null || true
    mv -f "$tmp" /etc/hosts || { rm -f "$tmp"; die "Не удалось записать /etc/hosts."; }
    ok "Записи добавлены в /etc/hosts (резервная копия: /etc/hosts.zapret.bak)."
    warn "Изменения могут конфликтовать с DNS-блокировками провайдера. Для отката: ./zapret.sh hosts remove"
}

hosts_remove() {
    require_root
    local tmp
    tmp="$(mktemp /etc/.hosts.zapret.XXXXXX)" || die "Не удалось создать временный файл в /etc."
    if grep -qF "$HOSTS_MARK_BEGIN" /etc/hosts 2>/dev/null && \
       ! grep -qF "$HOSTS_MARK_END" /etc/hosts 2>/dev/null; then
        rm -f "$tmp"
        die "В /etc/hosts найден BEGIN без END — исправьте файл вручную."
    fi
    if ! awk -v b="$HOSTS_MARK_BEGIN" -v e="$HOSTS_MARK_END" '
        $0==b {skip=1; next}
        $0==e {skip=0; next}
        !skip {print}
    ' /etc/hosts > "$tmp"; then
        rm -f "$tmp"
        die "Не удалось прочитать /etc/hosts."
    fi
    chmod 644 "$tmp" 2>/dev/null || true
    [[ -e /etc/hosts.zapret.bak ]] || cp -f /etc/hosts /etc/hosts.zapret.bak 2>/dev/null || true
    mv -f "$tmp" /etc/hosts || { rm -f "$tmp"; die "Не удалось записать /etc/hosts."; }
    ok "Блок zapret удалён из /etc/hosts."
}

hosts_show() {
    echo "Источник: $UTILS_DIR/hosts.txt"
    if [[ -f "$UTILS_DIR/hosts.txt" ]]; then
        _hosts_filter < "$UTILS_DIR/hosts.txt" | head -n 40
    else
        warn "Файл hosts.txt ещё не скачан. Выполните: ./zapret.sh update-lists"
    fi
    echo
    echo "Текущий блок в /etc/hosts:"
    awk -v b="$HOSTS_MARK_BEGIN" -v e="$HOSTS_MARK_END" '
        $0==b {show=1}
        show {print}
        $0==e {show=0}
    ' /etc/hosts 2>/dev/null || true
}
