#!/usr/bin/env bash

SELF="$(readlink -f -- "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
ROOT="$(cd -- "$(dirname -- "$SELF")" && pwd -P)"
ORIG_ARGS=("$@")

source "$ROOT/lib/common.sh"
source "$ROOT/lib/services.sh"
source "$ROOT/lib/permissions.sh"
source "$ROOT/lib/desktop.sh"
source "$ROOT/lib/firewall.sh"
source "$ROOT/lib/strategy.sh"
source "$ROOT/lib/test.sh"
source "$ROOT/lib/service.sh"
source "$ROOT/lib/update.sh"
source "$ROOT/lib/diagnostics.sh"
source "$ROOT/lib/menu.sh"

load_config
ensure_dirs

usage() {
    cat <<EOF
Zapret-Linux $ZAPRET_VERSION (канал: $(version_channel), nfqws $UPSTREAM_NFQWS_VERSION)

Использование: $(basename "$0") <команда> [параметры]

Команды:
  menu                         Интерактивное меню (по умолчанию)
  list                         Список стратегий
  start [стратегия] [опции]    Запустить в фоне
  run                          Запустить в foreground (для systemd)
  stop | kill                  Остановить и убрать правила firewall
  restart [стратегия]          Перезапустить
  status                       Показать состояние

  test [стратегия|all] [опции] Проверить доступность целей
  tune | auto-tune             Интерактивный автоподбор стратегии
  set <стратегия> [опции]      Сохранить стратегию в conf.env

  game-filter <off|tcp|udp|all>  Game filter (порты 1024-65535)
  ipset <status|loaded|none|any|update>
  update-lists                 Обновить списки Flowseal
  hosts <show|update|remove>   Записи GitHub/Telegram в /etc/hosts

  services [команда]           Доп. адреса по сервисам (вкл/выкл/добавить)
  desktop <install|remove|status>  Ярлык на рабочем столе и в меню
  permissions <install|status|test|remove>  Запуск без пароля sudo
  service <status|install|remove|start|stop|restart>
  diagnostics                  Диагностика
  install-deps | download-deps Установить nftables/curl
  config [show|path|edit]      Конфигурация
  version                      Версия
  help                         Эта справка

Опции start/set:
  -i, --interface IFACE        Сетевой интерфейс (any по умолчанию)
  -fb, --firewall-backend B    auto | nftables | iptables
  -gt, --gamefiltertcp         Game filter TCP 1024-65535
  -gu, --gamefilterudp         Game filter UDP 1024-65535
  --game-filter MODE           off | tcp | udp | all

Опции test:
  --quic                       Проверять HTTP/3 (нужен curl с HTTP3)
  --quick                      Только первые 5 HTTP-целей
  --targets FILE               Свой файл целей

Примеры:
  sudo ./zapret.sh test all
  sudo ./zapret.sh start general
  sudo ./zapret.sh start general-FAKE-TLS-AUTO -i wlan0
  sudo ./zapret.sh game-filter all
  sudo ./zapret.sh service install
  sudo ./zapret.sh ipset none
EOF
}

show_status() {
    echo "Zapret-Linux $ZAPRET_VERSION (канал: $(version_channel), nfqws $UPSTREAM_NFQWS_VERSION)"
    echo "Данные:    $DATA_ROOT"
    [[ "$CODE_ROOT" != "$DATA_ROOT" ]] && echo "Код:       $CODE_ROOT"
    echo "Стратегия: ${strategy:-?}"
    echo "Интерфейс: ${interface:-any}"
    echo "Backend:   ${firewall_backend:-auto}"
    echo "Game:      $(game_filter_mode)"
    echo "IPSet:     $(ipset_mode_status 2>/dev/null || echo "${ipset_mode:-?}")"
    echo "Сервисы:"
    services_status 2>/dev/null | sed 's/^/  /' || true

    local pid cur
    pid="$(current_pid)"
    cur="$(current_strategy_name)"
    if is_running; then
        [[ -n "$pid" ]] || pid="?"
        printf 'Процесс:   %sработает%s (PID %s)%s\n' "$GREEN" "$NC" "$pid" "${cur:+, стратегия: $cur}"
    else
        printf 'Процесс:   %sостановлен%s\n' "$YELLOW" "$NC"
    fi

    if is_root; then
        echo "Firewall:"
        firewall_status 2>/dev/null | head -n 8 | sed 's/^/  /' || true
    else
        echo "Firewall:  проверка требует root"
    fi

    if have systemctl && [[ -f "/etc/systemd/system/${SERVICE_NAME}.service" ]]; then
        if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
            echo "Сервис:    активен ($SERVICE_NAME)"
        else
            echo "Сервис:    установлен, не активен ($SERVICE_NAME)"
        fi
    else
        echo "Сервис:    не установлен"
    fi

    if [[ -s "$LOGFILE" ]]; then
        echo "Лог:"
        tail -n 5 "$LOGFILE" | sed 's/^/  /'
    fi
}

_set_game_filter_mode() {
    case "$1" in
        off) gamefiltertcp="false"; gamefilterudp="false" ;;
        tcp) gamefiltertcp="true";  gamefilterudp="false" ;;
        udp) gamefiltertcp="false"; gamefilterudp="true" ;;
        all) gamefiltertcp="true";  gamefilterudp="true" ;;
        *) die "Game filter: используйте off | tcp | udp | all" ;;
    esac
    save_config
    ok "Game filter: $1"
}

_restart_if_running() {
    if service_is_active; then
        info "Перезапускаю systemd-сервис..."
        systemctl restart "$SERVICE_NAME" 2>/dev/null || warn "Не удалось перезапустить сервис."
    elif is_running; then
        local current file
        current="$(current_strategy_name 2>/dev/null || true)"
        file="$(normalize_strategy "${current:-$strategy}")" || return 1
        info "Перезапускаю запущенный экземпляр..."
        restart_strategy "$STRATEGIES_DIR/$file"
    fi
}

install_deps() {
    require_root
    info "Устанавливаю зависимости (nftables, curl)..."

    local installed=0
    if have apt-get; then
        apt-get update -y && apt-get install -y nftables curl && installed=1
    elif have dnf; then
        dnf install -y nftables curl && installed=1
    elif have yum; then
        yum install -y nftables curl && installed=1
    elif have pacman; then
        pacman -Sy --needed --noconfirm nftables curl && installed=1
    elif have zypper; then
        zypper --non-interactive install nftables curl && installed=1
    elif have apk; then
        apk add --no-cache bash nftables curl && installed=1
    elif have xbps-install; then
        xbps-install -Sy nftables curl && installed=1
    elif have emerge; then
        emerge --ask=n net-firewall/nftables net-misc/curl && installed=1
    else
        warn "Не удалось определить пакетный менеджер. Установите вручную: nftables, curl."
        return 1
    fi

    if [[ "$installed" -ne 1 ]]; then
        err "Установка зависимостей завершилась ошибкой."
        return 1
    fi

    chmod +x "$ROOT"/zapret.sh "$ROOT"/install.sh "$ROOT"/uninstall.sh "$ROOT"/tune.sh 2>/dev/null || true
    find "$BIN" -maxdepth 1 -type f -name 'nfqws*' -exec chmod 755 {} + 2>/dev/null || true

    load_kernel_modules
    if have nft || have iptables; then
        ok "Зависимости готовы."
    else
        err "nftables/iptables всё ещё не найден."
        return 1
    fi
}

_parse_common_opts() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -i|--interface)
                [[ -n "${2:-}" ]] || die "Не указан интерфейс."
                [[ "$2" == "any" || "$2" =~ ^[A-Za-z0-9_.:@+-]+$ ]] || die "Некорректное имя интерфейса: $2"
                interface="$2"; shift 2 ;;
            -fb|--firewall-backend|--backend)
                [[ -n "${2:-}" ]] || die "Не указан backend."
                case "$2" in
                    auto|nftables|nft|iptables) ;;
                    *) die "Backend: auto | nftables | iptables" ;;
                esac
                firewall_backend="$2"; shift 2 ;;
            -gt|--gamefiltertcp)
                gamefiltertcp="true"; shift ;;
            -gu|--gamefilterudp)
                gamefilterudp="true"; shift ;;
            --game-filter)
                [[ -n "${2:-}" ]] || die "Не указан режим game filter."
                case "$2" in
                    off) gamefiltertcp="false"; gamefilterudp="false" ;;
                    tcp) gamefiltertcp="true";  gamefilterudp="false" ;;
                    udp) gamefiltertcp="false"; gamefilterudp="true" ;;
                    all) gamefiltertcp="true";  gamefilterudp="true" ;;
                    *) die "Game filter: off | tcp | udp | all" ;;
                esac
                shift 2 ;;
            -h|--help)
                usage; exit 0 ;;
            *)
                die "Неизвестный параметр: $1" ;;
        esac
    done
}

cmd="${1:-menu}"
[[ $# -gt 0 ]] && shift

case "$cmd" in
    menu)
        menu_main
        ;;

    list|strategies)
        list_strategies
        ;;

    start)
        require_root
        check_runtime_deps
        if service_is_active; then
            die "systemd-сервис уже активен. Используйте './zapret.sh service restart' или сначала остановите сервис."
        fi
        strat="${strategy}"
        if [[ $# -gt 0 && "$1" != -* ]]; then
            strat="$1"; shift
        fi
        _parse_common_opts "$@"
        file="$(normalize_strategy "$strat")" || die "Стратегия '$strat' не найдена. Список: ./zapret.sh list"
        strategy="$(strategy_label "$file")"
        save_config
        start_strategy "$STRATEGIES_DIR/$file" background
        ;;

    run|daemon)
        require_root
        if [[ -z "${INVOCATION_ID:-}" ]] && service_is_active; then
            die "systemd-сервис уже активен. Используйте './zapret.sh service restart' или сначала остановите сервис."
        fi
        check_runtime_deps
        strat="${strategy}"
        if [[ $# -gt 0 && "$1" != -* ]]; then
            strat="$1"; shift
        fi
        _parse_common_opts "$@"
        file="$(normalize_strategy "$strat")" || die "Стратегия '$strat' не найдена."
        start_strategy "$STRATEGIES_DIR/$file" foreground
        ;;

    stop|kill)
        require_root
        if [[ "${ZAPRET_STOP_FROM_SYSTEMD:-0}" == "1" ]]; then
            stop_strategy
        elif service_is_active; then
            service_stop
        else
            stop_strategy
        fi
        ;;

    restart)
        require_root
        check_runtime_deps
        if [[ $# -gt 0 && "$1" != -* ]]; then
            strategy="$1"; shift
        fi
        _parse_common_opts "$@"
        file="$(normalize_strategy "$strategy")" || die "Стратегия '$strategy' не найдена."
        strategy="$(strategy_label "$file")"
        save_config
        if service_is_active; then
            systemctl restart "$SERVICE_NAME" || die "Не удалось перезапустить сервис."
            ok "Сервис перезапущен."
        else
            restart_strategy "$STRATEGIES_DIR/$file"
        fi
        ;;

    status)
        show_status
        ;;

    test)
        require_root
        check_runtime_deps
        local_strat="all"
        TEST_QUIC="${TEST_QUIC:-0}"
        TEST_LIMIT=0
        if [[ $# -gt 0 && "$1" != -* ]]; then
            local_strat="$1"; shift
        fi
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --quic) TEST_QUIC=1; shift ;;
                --quick) TEST_LIMIT=5; shift ;;
                --targets)
                    [[ -n "${2:-}" ]] || die "Не указан файл целей."
                    [[ -f "$2" && ! -L "$2" ]] || die "Файл целей не найден или является ссылкой: $2"
                    target_real="$(readlink -f -- "$2")"
                    data_real="$(readlink -f -- "$DATA_ROOT")"
                    case "$target_real" in
                        "$data_real"/*) ;;
                        *) die "Файл целей должен находиться внутри $DATA_ROOT" ;;
                    esac
                    TEST_TARGETS_FILE="$target_real"; shift 2 ;;
                -h|--help) usage; exit 0 ;;
                *) die "Неизвестный параметр test: $1" ;;
            esac
        done
        if [[ "$TEST_QUIC" == "1" ]] && ! curl_http3_supported; then
            warn "curl не поддерживает HTTP3 — QUIC-проверка отключена."
            TEST_QUIC=0
        fi
        if [[ "$local_strat" == "all" ]]; then
            test_all 0
        else
            file="$(normalize_strategy "$local_strat")" || die "Стратегия '$local_strat' не найдена."
            load_targets "$TEST_TARGETS_FILE"
            service_was_active=0
            if service_is_active; then
                service_was_active=1
                info "Останавливаю systemd-сервис на время теста..."
                systemctl stop "$SERVICE_NAME" >/dev/null 2>&1 || true
                sleep 0.5
            fi
            test_one "$STRATEGIES_DIR/$file" 1 || true
            if [[ "$service_was_active" -eq 1 ]]; then
                systemctl start "$SERVICE_NAME" >/dev/null 2>&1 || warn "Не удалось запустить сервис обратно."
            fi
        fi
        ;;

    tune|auto-tune)
        require_root
        check_runtime_deps
        tune_strategies
        ;;

    set|strategy)
        if [[ "${1:-}" == "list" ]]; then
            list_strategies
            exit 0
        fi
        strat="${strategy}"
        if [[ $# -gt 0 && "$1" != -* ]]; then
            strat="$1"; shift
        fi
        _parse_common_opts "$@"
        file="$(normalize_strategy "$strat")" || die "Стратегия '$strat' не найдена."
        strategy="$(strategy_label "$file")"
        save_config
        ok "Сохранено: strategy=$strategy, interface=$interface, backend=$firewall_backend"
        info "Game filter: $(game_filter_mode)"
        ;;

    game-filter|gamefilter)
        require_root
        [[ -n "${1:-}" ]] || die "Использование: $(basename "$0") game-filter <off|tcp|udp|all>"
        _set_game_filter_mode "$1"
        _restart_if_running
        ;;

    ipset)
        sub="${1:-status}"
        shift || true
        case "$sub" in
            status) ipset_status ;;
            loaded|none|any)
                require_root
                ipset_set_mode "$sub"
                _restart_if_running
                ;;
            update)
                require_root
                ensure_ipset_full
                update_lists
                ;;
            *) die "Использование: $(basename "$0") ipset <status|loaded|none|any|update>" ;;
        esac
        ;;

    update-lists)
        update_lists
        ;;

    update-hosts)
        require_root
        hosts_apply
        ;;

    hosts)
        sub="${1:-show}"
        case "$sub" in
            show) hosts_show ;;
            update) require_root; hosts_apply ;;
            remove) require_root; hosts_remove ;;
            *) die "Использование: $(basename "$0") hosts <show|update|remove>" ;;
        esac
        ;;

    services|lists)
        services_command "$@"
        ;;

    desktop|shortcut)
        desktop_command "$@"
        ;;

    permissions|setup-permissions)
        permissions_command "$@"
        ;;

    service)
        sub="${1:-status}"
        case "$sub" in
            status) service_status ;;
            install) service_install; service_start ;;
            remove) service_remove ;;
            start) service_start ;;
            stop) service_stop ;;
            restart) service_restart ;;
            *) die "Использование: $(basename "$0") service <status|install|remove|start|stop|restart>" ;;
        esac
        ;;

    diagnostics|diag)
        diagnostics
        ;;

    install-deps|download-deps)
        install_deps
        ;;

    config)
        sub="${1:-show}"
        case "$sub" in
            show) show_config ;;
            path) echo "$CONF_FILE" ;;
            edit)
                [[ -f "$CONF_FILE" ]] || save_config
                edit_user_file "$CONF_FILE"
                ;;
            *) die "Использование: $(basename "$0") config <show|path|edit>" ;;
        esac
        ;;

    version|--version|-v)
        echo "Zapret-Linux $ZAPRET_VERSION"
        echo "Канал: $(version_channel)"
        echo "nfqws upstream: $UPSTREAM_NFQWS_VERSION"
        echo "Архитектура: $(uname -m)"
        if nfqws_version >/dev/null 2>&1; then
            echo "nfqws: $(nfqws_version)"
        fi
        ;;

    help|-h|--help)
        usage
        ;;

    *)
        err "Неизвестная команда: $cmd"
        echo
        usage
        exit 1
        ;;
esac
