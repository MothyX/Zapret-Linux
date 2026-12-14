#!/usr/bin/env bash

[[ -n "${_SERVICES_SH_LOADED:-}" ]] && return 0
_SERVICES_SH_LOADED=1

_services_error() { err "$*"; return 1; }

SERVICES_DIR="${SERVICES_DIR:-$LISTS/services}"

services_ensure_dir() {
    if [[ -L "$LISTS" || -L "$SERVICES_DIR" ]]; then
        err "Отказ: $LISTS или $SERVICES_DIR — символическая ссылка."
        return 1
    fi
    mkdir -p "$SERVICES_DIR" 2>/dev/null || return 1
    chmod 755 "$SERVICES_DIR" 2>/dev/null || true
    return 0
}

_service_name_from_path() {
    local b="${1##*/}"
    b="${b%.disabled}"
    b="${b%.txt}"
    printf '%s\n' "$b"
}

_service_enabled_path() {
    local name="$1"
    local f="$SERVICES_DIR/$name.txt"
    [[ -f "$f" && ! -L "$f" ]] || return 1
    printf '%s\n' "$f"
}

_service_disabled_path() {
    local name="$1"
    local f="$SERVICES_DIR/$name.txt.disabled"
    [[ -f "$f" && ! -L "$f" ]] || return 1
    printf '%s\n' "$f"
}

service_is_enabled() {
    local name="$1"
    [[ -f "$SERVICES_DIR/$name.txt" && ! -L "$SERVICES_DIR/$name.txt" ]]
}

_services_chown_all() {
    local name
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        data_chown "$SERVICES_DIR/$name.txt" "$SERVICES_DIR/$name.txt.disabled"
    done < <(services_names)
    data_chown "$SERVICES_DIR" 2>/dev/null || true
}

_service_valid_name() {
    [[ "${1:-}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]
}

_service_count_entries() {
    local f="$1" n
    [[ -f "$f" && ! -L "$f" ]] || { echo 0; return 0; }
    n="$(grep -cvE '^[[:space:]]*(#|$)' "$f" 2>/dev/null || true)"
    printf '%s\n' "${n:-0}"
}

services_names() {
    services_ensure_dir || return 0
    local f b
    for f in "$SERVICES_DIR"/*.txt "$SERVICES_DIR"/*.txt.disabled; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        b="$(_service_name_from_path "$f")"
        [[ -n "$b" ]] && printf '%s\n' "$b"
    done | sort -u
}

services_list() {
    services_ensure_dir || { err "Не удалось создать $SERVICES_DIR"; return 1; }
    local name enabled count total_enabled=0 total_disabled=0
    local enabled_names=() disabled_names=()

    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        if service_is_enabled "$name"; then
            enabled_names+=("$name")
        else
            disabled_names+=("$name")
        fi
    done < <(services_names)

    printf '%-22s %s\n' "СЕРВИС" "СТАТУС"
    printf '%-22s %s\n' "----------------------" "----------------------------------"

    for name in "${enabled_names[@]}"; do
        count="$(_service_count_entries "$SERVICES_DIR/$name.txt")"
        printf '%s%-22s включён%s  (%s адресов)\n' "$GREEN" "$name" "$NC" "$count"
        ((total_enabled++)) || true
    done
    for name in "${disabled_names[@]}"; do
        count="$(_service_count_entries "$SERVICES_DIR/$name.txt.disabled")"
        printf '%s%-22s выключен%s (%s адресов)\n' "$YELLOW" "$name" "$NC" "$count"
        ((total_disabled++)) || true
    done

    echo
    echo "Каталог: $SERVICES_DIR"
    echo "Включено: $total_enabled, выключено: $total_disabled"
    echo
    echo "Добавить домен:  $(basename "$SELF") services add <сервис> <домен>..."
    echo "Выключить:       $(basename "$SELF") services disable <сервис>"
    echo "Включить:        $(basename "$SELF") services enable <сервис>"
    echo "Новый сервис:    $(basename "$SELF") services create <имя>"
    echo "Пересобрать:     $(basename "$SELF") services sync"
}

_normalize_domain() {
    local d="${1:-}" prefix=""
    d="${d%$'\r'}"
    d="${d#"${d%%[![:space:]]*}"}"
    d="${d%"${d##*[![:space:]]}"}"
    [[ -n "$d" ]] || return 1

    d="${d,,}"
    if [[ "$d" == \^* ]]; then
        prefix="^"
        d="${d#^}"
    fi
    d="${d#http://}"
    d="${d#https://}"
    d="${d%%/*}"
    d="${d%%:*}"
    d="${d#www.}"
    d="${d#.}"
    d="${d%.}"
    [[ -n "$d" ]] || return 1
    [[ "$d" =~ ^[a-z0-9._-]+$ ]] || return 1
    printf '%s%s\n' "$prefix" "$d"
}

_services_create_header() {
    local name="$1" path="$2"
    cat > "$path" <<EOF
EOF
}

services_create() {
    local name="${1:-}"
    _service_valid_name "$name" || { _services_error "Некорректное имя сервиса: '$name' (разрешены A-Z, a-z, 0-9, точка, дефис, подчёркивание)"; return 1; }
    services_ensure_dir || { _services_error "Не удалось создать $SERVICES_DIR"; return 1; }

    local enabled="$SERVICES_DIR/$name.txt"
    local disabled="$SERVICES_DIR/$name.txt.disabled"
    if [[ -L "$enabled" || -L "$disabled" ]]; then
        _services_error "Отказ: файл сервиса '$name' — символическая ссылка."; return 1
    fi
    if [[ -f "$enabled" || -f "$disabled" ]]; then
        _services_error "Сервис '$name' уже существует."; return 1
    fi

    _services_create_header "$name" "$enabled"
    chmod 644 "$enabled" 2>/dev/null || true
    data_chown "$enabled"
    ok "Создан сервис: $name ($enabled)"
    services_sync
}

services_enable() {
    local name="${1:-}"
    _service_valid_name "$name" || { _services_error "Некорректное имя сервиса: '$name'"; return 1; }
    services_ensure_dir || { _services_error "Не удалось создать $SERVICES_DIR"; return 1; }

    local enabled="$SERVICES_DIR/$name.txt"
    local disabled="$SERVICES_DIR/$name.txt.disabled"

    if [[ -L "$enabled" || -L "$disabled" ]]; then
        _services_error "Отказ: файл сервиса '$name' — символическая ссылка."; return 1
    fi
    if [[ -f "$enabled" ]]; then
        info "Сервис '$name' уже включён."
    elif [[ -f "$disabled" ]]; then
        mv -f "$disabled" "$enabled" || { _services_error "Не удалось включить '$name'."; return 1; }
        chmod 644 "$enabled" 2>/dev/null || true
        data_chown "$enabled"
        ok "Сервис включён: $name"
    else
        _services_error "Сервис '$name' не найден. Создайте: $(basename "$SELF") services create $name"; return 1
    fi
    services_sync
}

services_disable() {
    local name="${1:-}"
    _service_valid_name "$name" || { _services_error "Некорректное имя сервиса: '$name'"; return 1; }
    services_ensure_dir || { _services_error "Не удалось создать $SERVICES_DIR"; return 1; }

    local enabled="$SERVICES_DIR/$name.txt"
    local disabled="$SERVICES_DIR/$name.txt.disabled"

    if [[ -L "$enabled" || -L "$disabled" ]]; then
        _services_error "Отказ: файл сервиса '$name' — символическая ссылка."; return 1
    fi
    if [[ -f "$enabled" ]]; then
        rm -f "$disabled"
        mv -f "$enabled" "$disabled" || { _services_error "Не удалось выключить '$name'."; return 1; }
        chmod 644 "$disabled" 2>/dev/null || true
        data_chown "$disabled"
        ok "Сервис выключен: $name"
    elif [[ -f "$disabled" ]]; then
        info "Сервис '$name' уже выключен."
    else
        _services_error "Сервис '$name' не найден."; return 1
    fi
    services_sync
}

services_toggle() {
    local name="${1:-}"
    _service_valid_name "$name" || { _services_error "Некорректное имя сервиса: '$name'"; return 1; }
    if service_is_enabled "$name"; then
        services_disable "$name"
    elif [[ -f "$SERVICES_DIR/$name.txt.disabled" ]]; then
        services_enable "$name"
    else
        _services_error "Сервис '$name' не найден."; return 1
    fi
}

services_enable_all() {
    services_ensure_dir || return 1
    local name changed=0
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        if [[ -f "$SERVICES_DIR/$name.txt.disabled" ]]; then
            if [[ -f "$SERVICES_DIR/$name.txt" ]]; then
                rm -f "$SERVICES_DIR/$name.txt.disabled"
            else
                mv -f "$SERVICES_DIR/$name.txt.disabled" "$SERVICES_DIR/$name.txt" || continue
                ((changed++)) || true
            fi
        fi
    done < <(services_names)
    _services_chown_all
    services_sync
    ok "Включено сервисов: $changed"
}

services_disable_all() {
    local keep_general="${1:-}"
    services_ensure_dir || return 1
    local name changed=0
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        if [[ "$keep_general" == "keep-general" && "$name" == "general" ]]; then
            continue
        fi
        if [[ -f "$SERVICES_DIR/$name.txt" ]]; then
            mv -f "$SERVICES_DIR/$name.txt" "$SERVICES_DIR/$name.txt.disabled" || continue
            ((changed++)) || true
        fi
    done < <(services_names)
    _services_chown_all
    services_sync
    ok "Выключено сервисов: $changed"
}

services_add() {
    local name="${1:-}"
    shift || true
    _service_valid_name "$name" || { _services_error "Некорректное имя сервиса: '$name'"; return 1; }
    [[ $# -gt 0 ]] || { _services_error "Укажите хотя бы один домен: $(basename "$SELF") services add $name example.com"; return 1; }
    services_ensure_dir || { _services_error "Не удалось создать $SERVICES_DIR"; return 1; }

    local enabled="$SERVICES_DIR/$name.txt"
    local disabled="$SERVICES_DIR/$name.txt.disabled"

    if [[ -L "$enabled" || -L "$disabled" ]]; then
        _services_error "Отказ: файл сервиса '$name' — символическая ссылка."; return 1
    fi
    if [[ -f "$disabled" ]]; then
        mv -f "$disabled" "$enabled" || { _services_error "Не удалось включить '$name'."; return 1; }
        info "Сервис '$name' был выключен — включаю."
    fi
    if [[ ! -f "$enabled" ]]; then
        _services_create_header "$name" "$enabled"
        info "Сервис '$name' создан."
    fi

    local raw d added=0
    for raw in "$@"; do
        if ! d="$(_normalize_domain "$raw")"; then
            warn "Пропущен некорректный домен: $raw"
            continue
        fi
        if grep -Fqx -- "$d" "$enabled" 2>/dev/null; then
            info "Уже есть в '$name': $d"
        else
            printf '%s\n' "$d" >> "$enabled" || { _services_error "Не удалось записать $enabled"; return 1; }
            ok "Добавлено в '$name': $d"
            ((added++)) || true
        fi
    done
    chmod 644 "$enabled" 2>/dev/null || true
    data_chown "$enabled"
    services_sync
    ((added > 0)) || info "Новых доменов не добавлено."
}

services_edit() {
    local name="${1:-}"
    _service_valid_name "$name" || { _services_error "Некорректное имя сервиса: '$name'"; return 1; }
    local file
    if file="$(_service_enabled_path "$name")"; then
        :
    elif file="$(_service_disabled_path "$name")"; then
        info "Сервис '$name' выключен; редактируется выключенный файл."
    else
        _services_error "Сервис '$name' не найден."; return 1
    fi

    edit_user_file "$file"
    services_sync
}

services_remove() {
    local name="${1:-}"
    local force="${2:-}"
    _service_valid_name "$name" || { _services_error "Некорректное имя сервиса: '$name'"; return 1; }
    local enabled="$SERVICES_DIR/$name.txt"
    local disabled="$SERVICES_DIR/$name.txt.disabled"
    [[ -f "$enabled" || -f "$disabled" ]] || { _services_error "Сервис '$name' не найден."; return 1; }

    if [[ "$force" != "--force" ]]; then
        local ans
        read -r -p "Удалить сервис '$name' со всеми адресами? [y/N]: " ans
        [[ "$ans" =~ ^[YyДд] ]] || { info "Отменено."; return 0; }
    fi
    rm -f "$enabled" "$disabled"
    ok "Сервис удалён: $name"
    services_sync
}

_services_write_aggregate() {
    local out="$1"
    shift
    local tmp
    if [[ $EUID -eq 0 ]]; then
        mkdir -p "$RUN_DIR" 2>/dev/null || true
        tmp="$(mktemp "$RUN_DIR/services.XXXXXX" 2>/dev/null)" || return 1
    else
        tmp="$(mktemp "$out.tmp.XXXXXX" 2>/dev/null)" || return 1
    fi

    {
        echo "# AUTO-GENERATED by zapret.sh services sync"
        echo "# Не редактируйте этот файл: он пересобирается из lists/services/*.txt"
        echo "# Обновлено: $(date '+%Y-%m-%d %H:%M:%S')"
        echo
    } > "$tmp" || { rm -f "$tmp"; return 1; }

    local -A seen=()
    local name file line
    for name in "$@"; do
        file="$(_service_enabled_path "$name" 2>/dev/null)" || continue
        printf '# --- %s.txt ---\n' "$name" >> "$tmp"
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line%$'\r'}"
            [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
            line="${line#"${line%%[![:space:]]*}"}"
            line="${line%"${line##*[![:space:]]}"}"
            [[ -n "$line" ]] || continue
            if [[ -z "${seen[$line]:-}" ]]; then
                seen["$line"]=1
                printf '%s\n' "$line" >> "$tmp"
            fi
        done < "$file"
        echo >> "$tmp"
    done

    chmod 644 "$tmp" 2>/dev/null || true
    if [[ $EUID -eq 0 ]]; then
        cp --remove-destination "$tmp" "$out" || { rm -f "$tmp"; return 1; }
        rm -f "$tmp"
    else
        mv -f "$tmp" "$out" || { rm -f "$tmp"; return 1; }
    fi
    data_chown "$out"
    return 0
}

services_sync() {
    local quiet="${1:-}"
    services_ensure_dir || return 1

    local name
    local -a all=() google=() discord=()

    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        service_is_enabled "$name" && all+=("$name")
    done < <(services_names)

    for name in general youtube google; do
        service_is_enabled "$name" && google+=("$name")
    done
    for name in general discord; do
        service_is_enabled "$name" && discord+=("$name")
    done

    _services_write_aggregate "$LISTS/list-general-user.txt" "${all[@]}" || return 1
    _services_write_aggregate "$LISTS/list-google-user.txt" "${google[@]}" || return 1
    _services_write_aggregate "$LISTS/list-discord-user.txt" "${discord[@]}" || return 1

    [[ "$quiet" == "quiet" ]] || ok "Сервисные списки синхронизированы (включено: ${#all[@]})."
    return 0
}

services_status() {
    local enabled=0 disabled=0 name
    while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        if service_is_enabled "$name"; then
            ((enabled++)) || true
        else
            ((disabled++)) || true
        fi
    done < <(services_names)
    echo "Сервисные списки: включено $enabled, выключено $disabled"
    echo "  каталог: $SERVICES_DIR"
    echo "  агрегат: $LISTS/list-general-user.txt"
}

_STUI_NAMES=()
_STUI_STATES=()
_STUI_COUNTS=()
_STUI_SEL=0
_STUI_DIRTY=0
_STUI_MESSAGE=""
_STUI_APPLIED=0
_STUI_ACTIVE=0
_STUI_ABORT=0
_STUI_RESTORE_STTY=""

_services_tui_load() {
    _STUI_NAMES=()
    _STUI_STATES=()
    _STUI_COUNTS=()

    local -a raw=()
    local name i
    while IFS= read -r name; do
        [[ -n "$name" ]] && raw+=("$name")
    done < <(services_names)

    for name in "${raw[@]}"; do
        [[ "$name" == "general" ]] && { _STUI_NAMES+=("$name"); break; }
    done
    for name in "${raw[@]}"; do
        [[ "$name" == "general" ]] || _STUI_NAMES+=("$name")
    done

    for ((i = 0; i < ${#_STUI_NAMES[@]}; i++)); do
        name="${_STUI_NAMES[$i]}"
        if service_is_enabled "$name"; then
            _STUI_STATES+=(1)
            _STUI_COUNTS+=("$(_service_count_entries "$SERVICES_DIR/$name.txt")")
        else
            _STUI_STATES+=(0)
            _STUI_COUNTS+=("$(_service_count_entries "$SERVICES_DIR/$name.txt.disabled")")
        fi
    done

    ((_STUI_SEL < ${#_STUI_NAMES[@]})) || _STUI_SEL=$((${#_STUI_NAMES[@]} - 1))
    ((_STUI_SEL >= 0)) || _STUI_SEL=0
}

_services_tui_restore() {
    [[ "${_STUI_ACTIVE:-0}" == "1" ]] || return 0
    [[ -n "${_STUI_RESTORE_STTY:-}" ]] && stty "$_STUI_RESTORE_STTY" 2>/dev/null || true
    printf '\033[?25h\033[?1049l' >&2
    _STUI_ACTIVE=0
}

_services_tui_enter() {
    printf '\033[?1049h\033[?25l\033[H\033[2J' >&2
    stty -echo -icanon min 1 time 0 2>/dev/null || true
    _STUI_ACTIVE=1
}

_services_tui_draw() {
    printf '\033[H\033[2J'
    printf '%s=== Сервисные списки (доп. адреса) ===%s\n' "$BOLD" "$NC"
    printf 'Стрелки ↑/↓ — выбор, пробел — вкл/выкл, Enter — применить, q — выход\n\n'

    local i name mark color file
    if [[ "${#_STUI_NAMES[@]}" -eq 0 ]]; then
        printf '%sНет сервисных файлов в %s%s\n' "$YELLOW" "$SERVICES_DIR" "$NC"
    else
        for ((i = 0; i < ${#_STUI_NAMES[@]}; i++)); do
            name="${_STUI_NAMES[$i]}"
            if [[ "${_STUI_STATES[$i]}" == "1" ]]; then
                mark="[x]"
                color="$GREEN"
            else
                mark="[ ]"
                color="$YELLOW"
            fi
            if ((i == _STUI_SEL)); then
                printf '\033[7m> %-3s %-22s %5s адр.\033[0m\n' "$mark" "$name" "${_STUI_COUNTS[$i]}"
            else
                printf '  %s%-3s %-22s%s %5s адр.\n' "$color" "$mark" "$name" "$NC" "${_STUI_COUNTS[$i]}"
            fi
        done
    fi

    echo
    if [[ "${#_STUI_NAMES[@]}" -gt 0 ]]; then
        name="${_STUI_NAMES[$_STUI_SEL]}"
        file="$SERVICES_DIR/$name.txt"
        [[ -f "$file" ]] || file="$SERVICES_DIR/$name.txt.disabled"
        printf 'Выбран: %s%s%s\n' "$BOLD" "$name" "$NC"
        printf 'Файл:   %s\n' "$file"
    fi

    echo
    printf 'a — все вкл   n — все выкл   g — только general\n'
    printf 'e — редактор  i — добавить домен   c — новый сервис   x — удалить\n'
    printf 's — sync      r — обновить из файлов\n'
    echo
    if [[ -n "${_STUI_MESSAGE:-}" ]]; then
        printf '%s%s%s\n' "$YELLOW" "$_STUI_MESSAGE" "$NC"
    else
        printf 'Enter — применить и выйти, q — выйти без изменений\n'
    fi
}

_services_tui_apply() {
    local i name enabled disabled changed=0
    for ((i = 0; i < ${#_STUI_NAMES[@]}; i++)); do
        name="${_STUI_NAMES[$i]}"
        enabled="$SERVICES_DIR/$name.txt"
        disabled="$SERVICES_DIR/$name.txt.disabled"

        if [[ "${_STUI_STATES[$i]}" == "1" ]]; then
            if [[ -f "$disabled" && ! -L "$disabled" ]]; then
                mv -f "$disabled" "$enabled" || { _STUI_MESSAGE="Ошибка: не удалось включить $name"; return 1; }
                chmod 644 "$enabled" 2>/dev/null || true
                data_chown "$enabled"
                ((changed++)) || true
            elif [[ ! -f "$enabled" || -L "$enabled" ]]; then
                _STUI_MESSAGE="Ошибка: файл сервиса $name не найден или является ссылкой."
                return 1
            fi
        else
            if [[ -f "$enabled" && ! -L "$enabled" ]]; then
                mv -f "$enabled" "$disabled" || { _STUI_MESSAGE="Ошибка: не удалось выключить $name"; return 1; }
                chmod 644 "$disabled" 2>/dev/null || true
                data_chown "$disabled"
                ((changed++)) || true
            elif [[ ! -f "$disabled" || -L "$disabled" ]]; then
                _STUI_MESSAGE="Ошибка: файл сервиса $name не найден или является ссылкой."
                return 1
            fi
        fi
    done

    if ((changed > 0)); then
        if ! services_sync quiet; then
            _STUI_MESSAGE="Ошибка синхронизации списков."
            return 1
        fi
    fi
    _STUI_APPLIED="$changed"
    _STUI_DIRTY=0
    return 0
}

_services_tui_leave_for_prompt() {
    _services_tui_restore
    clear 2>/dev/null || true
}

_services_tui_action_edit() {
    ((_STUI_DIRTY)) && { _services_tui_apply || return 0; }
    local name="${_STUI_NAMES[$_STUI_SEL]:-}"
    [[ -n "$name" ]] || return 0
    _services_tui_leave_for_prompt
    services_edit "$name" || true
    echo
    read -r -p "Нажмите Enter для возврата..." _ || true
    _services_tui_enter
    _services_tui_load
    _STUI_MESSAGE="Файл обновлён."
}

_services_tui_action_add() {
    ((_STUI_DIRTY)) && { _services_tui_apply || return 0; }
    local selected="${_STUI_NAMES[$_STUI_SEL]:-general}"
    local name domains
    _services_tui_leave_for_prompt
    read -r -p "Сервис [$selected]: " name
    [[ -n "$name" ]] || name="$selected"
    if ! _service_valid_name "$name"; then
        err "Некорректное имя сервиса: $name"
        read -r -p "Нажмите Enter..." _ || true
        _services_tui_enter
        _services_tui_load
        return 0
    fi
    read -r -p "Домены через пробел: " domains
    if [[ -n "$domains" ]]; then
        local -a arr=()
        read -r -a arr <<< "$domains"
        services_add "$name" "${arr[@]}" || true
    fi
    echo
    read -r -p "Нажмите Enter для возврата..." _ || true
    _services_tui_enter
    _services_tui_load
    _STUI_MESSAGE="Домены добавлены."
}

_services_tui_action_create() {
    ((_STUI_DIRTY)) && { _services_tui_apply || return 0; }
    local name
    _services_tui_leave_for_prompt
    read -r -p "Имя нового сервиса: " name
    if [[ -n "$name" ]]; then
        if _service_valid_name "$name"; then
            services_create "$name" || true
        else
            err "Некорректное имя сервиса: $name"
        fi
    fi
    echo
    read -r -p "Нажмите Enter для возврата..." _ || true
    _services_tui_enter
    _services_tui_load
    _STUI_MESSAGE="Список сервисов обновлён."
}

_services_tui_action_remove() {
    ((_STUI_DIRTY)) && { _services_tui_apply || return 0; }
    local name="${_STUI_NAMES[$_STUI_SEL]:-}"
    [[ -n "$name" ]] || return 0
    local ans
    _services_tui_leave_for_prompt
    read -r -p "Удалить сервис '$name' со всеми адресами? [y/N]: " ans
    if [[ "$ans" =~ ^[YyДд] ]]; then
        services_remove "$name" --force || true
    fi
    echo
    read -r -p "Нажмите Enter для возврата..." _ || true
    _services_tui_enter
    _services_tui_load
    _STUI_MESSAGE="Список сервисов обновлён."
}

services_tui() {
    if [[ ! -t 0 || ! -t 1 ]]; then
        err "Интерактивный выбор требует терминал."
        return 1
    fi
    have stty || { err "Не найден stty — интерактивный режим недоступен."; return 1; }
    services_ensure_dir || { err "Не удалось создать $SERVICES_DIR"; return 1; }

    _STUI_SEL=0
    _STUI_DIRTY=0
    _STUI_MESSAGE=""
    _STUI_APPLIED=0
    _STUI_ABORT=0
    _STUI_RESTORE_STTY="$(stty -g 2>/dev/null || true)"
    [[ -n "$_STUI_RESTORE_STTY" ]] || { err "Не удалось сохранить настройки терминала."; return 1; }

    trap '_STUI_ABORT=1; _services_tui_restore' INT TERM
    _services_tui_enter
    _services_tui_load

    local rc=1 confirm=0 key rest i
    while true; do
        [[ "$_STUI_ABORT" == "1" ]] && { rc=130; break; }
        _services_tui_draw

        IFS= read -rsn1 key || key=""
        if [[ "$key" == $'\x1b' ]]; then
            rest=""
            IFS= read -rsn2 -t 0.05 rest || true
            key+="$rest"
        fi
        [[ "$_STUI_ABORT" == "1" ]] && { rc=130; break; }

        if ((confirm)); then
            case "$key" in
                y|Y|д|Д) rc=1; break ;;
                *) confirm=0; _STUI_MESSAGE="Выход отменён."; continue ;;
            esac
        fi

        case "$key" in
            $'\x1b[A'|$'\x1bOA'|k|K)
                ((_STUI_SEL > 0)) && _STUI_SEL=$((_STUI_SEL - 1))
                ;;
            $'\x1b[B'|$'\x1bOB'|j|J)
                ((_STUI_SEL < ${#_STUI_NAMES[@]} - 1)) && _STUI_SEL=$((_STUI_SEL + 1))
                ;;
            ' ')
                if [[ "${#_STUI_NAMES[@]}" -gt 0 ]]; then
                    if [[ "${_STUI_STATES[$_STUI_SEL]}" == "1" ]]; then
                        _STUI_STATES[$_STUI_SEL]=0
                    else
                        _STUI_STATES[$_STUI_SEL]=1
                    fi
                    _STUI_DIRTY=1
                    _STUI_MESSAGE=""
                fi
                ;;
            ''|$'\n'|$'\r')
                if ((_STUI_DIRTY)); then
                    if _services_tui_apply; then
                        ((_STUI_APPLIED > 0)) && rc=0 || rc=1
                        break
                    fi
                else
                    rc=1
                    break
                fi
                ;;
            a|A)
                for ((i = 0; i < ${#_STUI_STATES[@]}; i++)); do _STUI_STATES[$i]=1; done
                _STUI_DIRTY=1
                _STUI_MESSAGE="Все сервисы будут включены."
                ;;
            n|N|d|D)
                for ((i = 0; i < ${#_STUI_STATES[@]}; i++)); do _STUI_STATES[$i]=0; done
                _STUI_DIRTY=1
                _STUI_MESSAGE="Все сервисы будут выключены."
                ;;
            g|G)
                for ((i = 0; i < ${#_STUI_STATES[@]}; i++)); do
                    if [[ "${_STUI_NAMES[$i]}" == "general" ]]; then _STUI_STATES[$i]=1; else _STUI_STATES[$i]=0; fi
                done
                _STUI_DIRTY=1
                _STUI_MESSAGE="Оставлен только general."
                ;;
            r|R)
                _services_tui_load
                _STUI_DIRTY=0
                _STUI_MESSAGE="Состояние обновлено из файлов."
                ;;
            e|E)
                _services_tui_action_edit
                ;;
            i|I)
                _services_tui_action_add
                ;;
            c|C)
                _services_tui_action_create
                ;;
            x|X|$'\x7f'|$'\b')
                _services_tui_action_remove
                ;;
            s|S)
                if ((_STUI_DIRTY)); then
                    _services_tui_apply || continue
                fi
                if services_sync quiet; then
                    _STUI_MESSAGE="Списки синхронизированы."
                else
                    _STUI_MESSAGE="Ошибка синхронизации списков."
                fi
                ;;
            q|Q|$'\x1b')
                if ((_STUI_DIRTY)); then
                    confirm=1
                    _STUI_MESSAGE="Есть изменения. Выйти без сохранения? y/N"
                else
                    rc=1
                    break
                fi
                ;;
            *)
                ;;
        esac
    done

    _services_tui_restore
    trap - INT TERM
    return "$rc"
}

services_command() {
    local sub="${1:-list}"
    shift || true
    case "$sub" in
        list|status)
            services_list
            ;;
        enable)
            services_enable "${1:-}"
            ;;
        disable)
            services_disable "${1:-}"
            ;;
        toggle)
            services_toggle "${1:-}"
            ;;
        enable-all)
            services_enable_all
            ;;
        disable-all)
            services_disable_all "${1:-}"
            ;;
        add)
            services_add "$@"
            ;;
        create|new)
            services_create "${1:-}"
            ;;
        edit)
            services_edit "${1:-}"
            ;;
        remove|delete|rm)
            services_remove "${1:-}" "${2:-}"
            ;;
        sync)
            services_sync
            ;;
        path)
            echo "$SERVICES_DIR"
            ;;
        -h|--help|help)
            cat <<EOF
Использование: $(basename "$0") services <команда> [аргументы]

Команды:
  list                     Показать сервисы и их состояние
  enable <имя>             Включить сервис
  disable <имя>            Выключить сервис
  toggle <имя>             Переключить сервис
  enable-all               Включить все сервисы
  disable-all [keep-general]  Выключить все (с keep-general — оставить general)
  add <имя> <домен>...     Добавить домены в сервис (создаст при необходимости)
  create <имя>             Создать новый пустой сервис
  edit <имя>               Открыть файл сервиса в редакторе
  remove <имя> [--force]   Удалить сервис
  sync                     Пересобрать агрегаты list-*-user.txt
  path                     Показать каталог сервисов

Новый файл lists/services/<имя>.txt включается автоматически.
Выключенные файлы имеют суффикс .txt.disabled.
EOF
            ;;
        *)
            _services_error "Неизвестная команда services: $sub (см. services --help)"; return 1
            ;;
    esac
}
