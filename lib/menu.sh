#!/usr/bin/env bash

[[ -n "${_MENU_SH_LOADED:-}" ]] && return 0
_MENU_SH_LOADED=1

_menu_clear() {
    [[ -t 1 ]] && clear 2>/dev/null || true
}

_menu_pause() {
    echo
    read -r -p "Нажмите Enter для продолжения..." _ || true
}

_pick_strategy() {
    local -a files=()
    local f i=1 choice
    while IFS= read -r f; do
        files+=("$f")
    done < <(get_strategies)

    if [[ "${#files[@]}" -eq 0 ]]; then
        err "В $STRATEGIES_DIR нет стратегий."
        return 1
    fi

    echo "Доступные стратегии:" >&2
    for f in "${files[@]}"; do
        printf '  %2d. %s\n' "$i" "$(strategy_label "$f")" >&2
        ((i++))
    done
    echo >&2
    read -r -p "Номер или имя стратегии [${strategy:-general}]: " choice

    if [[ -z "$choice" ]]; then
        choice="${strategy:-general}"
    fi

    if [[ "$choice" =~ ^[0-9]+$ ]]; then
        local idx=$((10#$choice - 1))
        if [[ "$idx" -ge 0 && "$idx" -lt "${#files[@]}" ]]; then
            printf '%s\n' "${files[$idx]}"
            return 0
        fi
        err "Нет стратегии с номером $choice."
        return 1
    fi

    normalize_strategy "$choice" || { err "Стратегия '$choice' не найдена."; return 1; }
}

_apply_game_filter_choice() {
    local mode="$1"
    case "$mode" in
        off) gamefiltertcp="false"; gamefilterudp="false" ;;
        tcp) gamefiltertcp="true";  gamefilterudp="false" ;;
        udp) gamefiltertcp="false"; gamefilterudp="true" ;;
        all) gamefiltertcp="true";  gamefilterudp="true" ;;
        *) err "Неизвестный режим game filter: $mode"; return 1 ;;
    esac
    save_config
    ok "Game filter: $mode"
}

menu_start() {
    _menu_clear
    echo "=== Запуск Zapret ==="
    local file iface gf
    file="$(_pick_strategy)" || { _menu_pause; return; }

    read -r -p "Интерфейс (any / имя) [$interface]: " iface
    if [[ -n "$iface" ]]; then
        if [[ "$iface" == "any" || "$iface" =~ ^[A-Za-z0-9_.:@+-]+$ ]]; then
            interface="$iface"
        else
            err "Некорректное имя интерфейса: $iface"
            _menu_pause
            return
        fi
    fi

    read -r -p "Game filter off/tcp/udp/all [$(game_filter_mode)]: " gf
    if [[ -n "$gf" ]]; then
        _apply_game_filter_choice "$gf" || { _menu_pause; return; }
    fi

    strategy="$(strategy_label "$file")"
    save_config
    priv_run start
    _menu_pause
}

menu_game_filter() {
    _menu_clear
    echo "=== Game filter ==="
    echo "  Текущий режим: $(game_filter_mode)"
    echo "  off — только стандартные порты"
    echo "  tcp — TCP 1024-65535"
    echo "  udp — UDP 1024-65535"
    echo "  all — TCP+UDP 1024-65535"
    echo
    local mode
    read -r -p "Режим [off/tcp/udp/all]: " mode
    [[ -n "$mode" ]] || return 0
    _apply_game_filter_choice "$mode" || { _menu_pause; return; }

    if is_running; then
        local ans
        read -r -p "Перезапустить сейчас с новым фильтром? [Y/n]: " ans
        if [[ ! "$ans" =~ ^[NnНн] ]]; then
            priv_run restart
        fi
    fi
    _menu_pause
}

menu_ipset() {
    _menu_clear
    echo "=== Режим ipset ==="
    ipset_status
    echo
    echo "  loaded — полный список подсетей (рекомендуется)"
    echo "  none   — только домены из hostlist"
    echo "  any    — весь трафик на выбранных портах"
    echo
    local mode
    read -r -p "Режим [loaded/none/any]: " mode
    [[ -n "$mode" ]] || return 0
    priv_run ipset "$mode" || { _menu_pause; return; }
    _menu_pause
}

menu_update() {
    _menu_clear
    echo "=== Обновление списков ==="
    update_lists
    echo
    local ans
    read -r -p "Применить hosts-записи в /etc/hosts? [y/N]: " ans
    if [[ "$ans" =~ ^[YyДд] ]]; then
        if ! priv_run hosts update; then
            info "Для изменения /etc/hosts нужен явный sudo."
            if have sudo; then
                sudo -- "$SELF" hosts update
            elif have doas; then
                doas -- "$SELF" hosts update
            fi
        fi
    fi
    _menu_pause
}

menu_service() {
    _menu_clear
    echo "=== systemd-сервис ==="
    service_status || true
    echo
    echo "  1) Установить и включить"
    echo "  2) Запустить"
    echo "  3) Остановить"
    echo "  4) Перезапустить"
    echo "  5) Удалить"
    echo "  0) Назад"
    local choice
    read -r -p "Выбор: " choice
    case "$choice" in
        1) priv_run service install && priv_run service start ;;
        2) priv_run service start ;;
        3) priv_run service stop ;;
        4) priv_run service restart ;;
        5) priv_run service remove ;;
        0) return 0 ;;
        *) err "Неизвестный пункт" ;;
    esac
    _menu_pause
}

menu_config() {
    _menu_clear
    echo "=== Конфигурация ==="
    show_config
    echo
    local ans
    read -r -p "Открыть редактор? [y/N]: " ans
    if [[ "$ans" =~ ^[YyДд] ]]; then
        edit_user_file "$CONF_FILE"
    fi
    _menu_pause
}

menu_test() {
    _menu_clear
    echo "=== Тестирование стратегий ==="
    echo "Это может занять несколько минут."
    echo "Другие средства обхода должны быть отключены."
    echo
    local choice
    read -r -p "Тестировать все стратегии? [Y/n]: " choice
    if [[ "$choice" =~ ^[NnНн] ]]; then
        local file
        file="$(_pick_strategy)" || { _menu_pause; return; }
        priv_run test "$(basename "$file")"
    else
        priv_run test all
    fi
    _menu_pause
}

_menu_services_maybe_restart() {
    is_running || return 0
    local ans
    read -r -p "Применить изменения сейчас (перезапустить Zapret)? [Y/n]: " ans
    [[ "$ans" =~ ^[NnНн] ]] && return 0
    priv_run restart
}

menu_services_text() {
    while true; do
        _menu_clear
        echo "=== Сервисные списки (дополнительные адреса) ==="
        echo
        services_list || true
        echo
        echo "  1) Включить/выключить сервис"
        echo "  2) Включить все сервисы"
        echo "  3) Выключить все сервисы"
        echo "  4) Выключить все, кроме general"
        echo "  5) Добавить домен в сервис"
        echo "  6) Создать новый сервис"
        echo "  7) Редактировать файл сервиса"
        echo "  8) Пересобрать агрегаты"
        echo "  0) Назад"
        echo "-----------------------------------------------"
        local choice name domains
        read -r -p "Выбор: " choice || return 0
        case "$choice" in
            1)
                read -r -p "Имя сервиса: " name
                [[ -n "$name" ]] || continue
                services_toggle "$name" || true
                _menu_services_maybe_restart
                _menu_pause
                ;;
            2)
                services_enable_all || true
                _menu_services_maybe_restart
                _menu_pause
                ;;
            3)
                read -r -p "Точно выключить ВСЕ сервисы, включая general? [y/N]: " domains
                if [[ "$domains" =~ ^[YyДд] ]]; then
                    services_disable_all || true
                    _menu_services_maybe_restart
                fi
                _menu_pause
                ;;
            4)
                services_disable_all keep-general || true
                _menu_services_maybe_restart
                _menu_pause
                ;;
            5)
                read -r -p "Имя сервиса (например discord): " name
                [[ -n "$name" ]] || continue
                read -r -p "Домены через пробел: " domains
                [[ -n "$domains" ]] || continue
                local -a domain_arr=()
                read -r -a domain_arr <<< "$domains"
                services_add "$name" "${domain_arr[@]}" || true
                _menu_services_maybe_restart
                _menu_pause
                ;;
            6)
                read -r -p "Имя нового сервиса: " name
                [[ -n "$name" ]] || continue
                services_create "$name" || true
                _menu_services_maybe_restart
                _menu_pause
                ;;
            7)
                read -r -p "Имя сервиса: " name
                [[ -n "$name" ]] || continue
                services_edit "$name" || true
                _menu_services_maybe_restart
                _menu_pause
                ;;
            8)
                services_sync || true
                _menu_services_maybe_restart
                _menu_pause
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                warn "Неизвестный пункт меню"
                sleep 1
                ;;
        esac
    done
}

menu_services() {
    if [[ -t 0 && -t 1 ]] && have stty; then
        if services_tui; then
            _menu_services_maybe_restart
            _menu_pause
        fi
        return 0
    fi
    menu_services_text
}

menu_desktop() {
    _menu_clear
    echo "=== Ярлык на рабочем столе ==="
    desktop_status || true
    echo
    echo "  1) Создать/обновить ярлык"
    echo "  2) Удалить ярлык"
    echo "  0) Назад"
    local choice
    read -r -p "Выбор: " choice
    case "$choice" in
        1) desktop_install ;;
        2) desktop_remove ;;
        0) return 0 ;;
        *) err "Неизвестный пункт" ;;
    esac
    _menu_pause
}

menu_permissions() {
    _menu_clear
    echo "=== Запуск без пароля sudo ==="
    permissions_status || true
    echo
    echo "  1) Настроить запуск без пароля"
    echo "  2) Проверить"
    echo "  3) Удалить настройки"
    echo "  0) Назад"
    local choice
    read -r -p "Выбор: " choice
    case "$choice" in
        1)
            if is_root; then
                permissions_install
            elif have sudo; then
                info "Для обновления root-owned кода нужен пароль sudo."
                sudo -- "$SELF" permissions install
            elif have doas; then
                info "Для обновления root-owned кода нужен пароль doas."
                doas -- "$SELF" permissions install
            else
                err "Не найдены sudo/doas."
            fi
            if [[ $EUID -ne 0 && -d "$PRIV_CODE_ROOT/strategies" ]]; then
                STRATEGIES_DIR="$PRIV_CODE_ROOT/strategies"
            fi
            ;;
        2) permissions_test || true ;;
        3)
            priv_run permissions remove
            if [[ $EUID -ne 0 ]]; then
                STRATEGIES_DIR="$CODE_ROOT/strategies"
            fi
            ;;
        0) return 0 ;;
        *) err "Неизвестный пункт" ;;
    esac
    _menu_pause
}

menu_main() {
    while true; do
        _menu_clear
        echo "==============================================="
        echo "        Zapret-Linux $ZAPRET_VERSION"
        echo "        nfqws $UPSTREAM_NFQWS_VERSION"
        echo "==============================================="
        echo "  Стратегия:   ${strategy:-general}"
        echo "  Интерфейс:   ${interface:-any}"
        echo "  Game filter: $(game_filter_mode)"
        echo "  ipset:       $(ipset_mode_status 2>/dev/null || echo "${ipset_mode:-?}")"
        if is_running; then
            echo "  Статус:      ${GREEN}работает${NC} (PID $(current_pid))"
        else
            echo "  Статус:      ${YELLOW}остановлен${NC}"
        fi
        echo "-----------------------------------------------"
        echo "  1) Запустить"
        echo "  2) Остановить"
        echo "  3) Статус"
        echo "  4) Список стратегий"
        echo "  5) Тест стратегий"
        echo "  6) Game filter"
        echo "  7) Режим ipset"
        echo "  8) Обновить списки"
        echo "  9) systemd-сервис"
        echo " 10) Диагностика"
        echo " 11) Конфигурация"
        echo " 12) Сервисные списки (доп. адреса)"
        echo " 13) Ярлык на рабочем столе"
        echo " 14) Запуск без пароля"
        echo "  0) Выход"
        echo "-----------------------------------------------"
        local choice
        read -r -p "Выбор: " choice || return 0
        case "$choice" in
            1) menu_start ;;
            2) priv_run stop; _menu_pause ;;
            3) show_status; _menu_pause ;;
            4) _menu_clear; list_strategies; _menu_pause ;;
            5) menu_test ;;
            6) menu_game_filter ;;
            7) menu_ipset ;;
            8) menu_update ;;
            9) menu_service ;;
            10) _menu_clear; priv_run diagnostics; _menu_pause ;;
            11) menu_config ;;
            12) menu_services ;;
            13) menu_desktop ;;
            14) menu_permissions ;;
            0|q|Q) return 0 ;;
            *) warn "Неизвестный пункт меню"; sleep 1 ;;
        esac
    done
}
