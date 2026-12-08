#!/usr/bin/env bash

[[ -n "${_STRATEGY_SH_LOADED:-}" ]] && return 0
_STRATEGY_SH_LOADED=1

NFQWS_BIN="${NFQWS_BIN:-}"
NFQWS_ARGS=()
STRATEGY_ARGS=()
STRATEGY_TCP_PORTS=""
STRATEGY_UDP_PORTS=""

DEFAULT_TCP_PORTS="80,443,2053,2083,2087,2096,8443"
DEFAULT_UDP_PORTS="443,19294-19344,50000-50100"

parse_bat_strategy() {
    local file="$1"
    local content line joined="" grabbing=0
    local tcp="" udp=""

    content="$(tr -d '\r' < "$file")"

    while IFS= read -r line; do
        if (( grabbing == 0 )); then
            [[ "$line" == *winws*.exe* ]] || continue
            grabbing=1
        fi
        if [[ "$line" == *'^' ]]; then
            joined+="${line%^} "
        else
            joined+="$line"
            break
        fi
    done <<< "$content"

    (( grabbing == 1 )) || die "В файле $file не найдена строка запуска winws*.exe"

    joined="${joined#*winws*.exe}"
    joined="${joined//\"/}"
    joined="${joined//%BIN%/${BIN%/}/}"
    joined="${joined//%LISTS%/${LISTS%/}/}"
    joined="${joined//%GameFilterTCP%/$GAME_TCP}"
    joined="${joined//%GameFilterUDP%/$GAME_UDP}"
    joined="${joined//^!/!}"

    if [[ "$joined" == *%[A-Za-z0-9_]*%* ]]; then
        die "В $file остались неподдерживаемые переменные %VAR%. Перепишите стратегию в .conf."
    fi

    if [[ "$joined" =~ --wf-tcp(-out)?=([0-9,-]+) ]]; then
        tcp="${BASH_REMATCH[2]}"
    fi
    if [[ "$joined" =~ --wf-udp(-out)?=([0-9,-]+) ]]; then
        udp="${BASH_REMATCH[2]}"
    fi

    local -a raw=()
    read -r -a raw <<< "$joined"

    STRATEGY_ARGS=()
    local tok
    for tok in "${raw[@]}"; do
        [[ -z "$tok" ]] && continue
        [[ "$tok" == --wf-tcp=* || "$tok" == --wf-udp=* ||
           "$tok" == --wf-tcp-out=* || "$tok" == --wf-udp-out=* ]] && continue
        STRATEGY_ARGS+=("$tok")
    done

    STRATEGY_TCP_PORTS="${tcp:-$DEFAULT_TCP_PORTS}"
    STRATEGY_UDP_PORTS="${udp:-$DEFAULT_UDP_PORTS}"
}

build_strategy_args() {
    local file="$1" root real
    [[ -f "$file" && ! -L "$file" ]] || die "Файл стратегии не найден: $file"

    root="$(readlink -f -- "$STRATEGIES_DIR" 2>/dev/null)" || die "Недоступен каталог стратегий: $STRATEGIES_DIR"
    real="$(readlink -f -- "$file" 2>/dev/null)" || die "Не удалось разрешить путь стратегии: $file"
    [[ "$real" == "$root"/* ]] || die "Недопустимый путь стратегии: $file"

    read_game_filter
    NFQWS_BIN="$(find_nfqws)" || die "Не найден nfqws в $BIN"
    STRATEGY_ARGS=()
    STRATEGY_TCP_PORTS=""
    STRATEGY_UDP_PORTS=""

    case "$file" in
        *.conf)
            source "$file" || die "Синтаксическая ошибка в стратегии: $file"
            ;;
        *.bat)
            parse_bat_strategy "$file"
            ;;
        *)
            die "Неизвестный формат стратегии: $file (ожидается .conf или .bat)"
            ;;
    esac

    [[ -n "$STRATEGY_TCP_PORTS" ]] || STRATEGY_TCP_PORTS="$DEFAULT_TCP_PORTS"
    [[ -n "$STRATEGY_UDP_PORTS" ]] || STRATEGY_UDP_PORTS="$DEFAULT_UDP_PORTS"

    if [[ "${#STRATEGY_ARGS[@]}" -eq 0 ]]; then
        die "Стратегия $file не содержит аргументов nfqws."
    fi

    local -a wf_filtered=()
    local a ipset_state="none"
    if declare -F ipset_mode_status >/dev/null 2>&1; then
        ipset_state="$(ipset_mode_status 2>/dev/null || echo none)"
    fi
    for a in "${STRATEGY_ARGS[@]}"; do
        [[ "$a" == --wf-tcp=* || "$a" == --wf-udp=* ]] && continue
        wf_filtered+=("$a")
    done

    local -a filtered=()
    if [[ "$ipset_state" == "any" ]]; then
        for a in "${wf_filtered[@]}"; do
            [[ "$a" == --ipset=* || "$a" == --hostlist=* || "$a" == --hostlist-domains=* ]] && continue
            filtered+=("$a")
        done
    elif [[ "$ipset_state" == "none" ]]; then
        local -a out=() block=()
        local has_host=0
        _flush_none_block() {
            if ((${#block[@]})) && [[ "$has_host" == "1" ]]; then
                ((${#out[@]})) && out+=("--new")
                out+=("${block[@]}")
            fi
            block=(); has_host=0
        }
        for a in "${wf_filtered[@]}"; do
            if [[ "$a" == "--new" ]]; then
                _flush_none_block
            else
                [[ "$a" == --ipset=* ]] && continue
                block+=("$a")
                [[ "$a" == --hostlist=* || "$a" == --hostlist-domains=* ]] && has_host=1
            fi
        done
        _flush_none_block
        unset -f _flush_none_block
        filtered=("${out[@]}")
    else
        filtered=("${wf_filtered[@]}")
    fi

    if [[ "${#filtered[@]}" -eq 0 ]]; then
        die "В режиме ipset=none у стратегии нет hostlist-профилей: $file"
    fi

    if declare -F services_sync >/dev/null 2>&1; then
        services_sync quiet >/dev/null 2>&1 || \
            warn "Не удалось пересобрать сервисные списки; используются существующие агрегаты."
    fi

    local -a with_services=()
    local i next
    for ((i = 0; i < ${#filtered[@]}; i++)); do
        a="${filtered[$i]}"
        with_services+=("$a")
        next="${filtered[$((i + 1))]:-}"
        case "$a" in
            "--hostlist=$LISTS/list-general.txt")
                [[ "$next" == "--hostlist=$LISTS/list-general-user.txt" ]] || \
                    with_services+=("--hostlist=$LISTS/list-general-user.txt")
                ;;
            "--hostlist=$LISTS/list-google.txt")
                with_services+=("--hostlist=$LISTS/list-google-user.txt")
                ;;
            "--hostlist-domains=discord.media")
                with_services+=("--hostlist=$LISTS/list-discord-user.txt")
                ;;
        esac
    done

    NFQWS_ARGS=(
        "--qnum=$QNUM"
        "--dpi-desync-fwmark=$FWMARK"
        "--pidfile=$PIDFILE"
    )
    if [[ "${DEBUG:-0}" == "1" ]]; then
        NFQWS_ARGS+=("--debug=1")
    fi
    NFQWS_ARGS+=("${with_services[@]}")

    debug_log "Стратегия: $file"
    debug_log "TCP-порты: $STRATEGY_TCP_PORTS"
    debug_log "UDP-порты: $STRATEGY_UDP_PORTS"
    debug_log "Аргументов nfqws: ${#NFQWS_ARGS[@]}"
}

_stop_by_pidfile() {
    local pid=""
    if [[ -f "$PIDFILE" ]]; then
        pid="$(cat "$PIDFILE" 2>/dev/null || true)"
    fi

    if [[ -n "$pid" ]] && ! { [[ -r "/proc/$pid/cmdline" ]] && tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q 'nfqws'; }; then
        pid=""
    fi

    if pid_alive "$pid"; then
        debug_log "Останавливаю nfqws (pid $pid)"
        kill "$pid" 2>/dev/null || true
        local i
        for i in {1..30}; do
            pid_alive "$pid" || break
            sleep 0.1
        done
        if pid_alive "$pid"; then
            warn "nfqws не завершился за 3 секунды, отправляю SIGKILL."
            kill -9 "$pid" 2>/dev/null || true
        fi
    fi

    local bin
    bin="$(find_nfqws 2>/dev/null || true)"
    if [[ -n "$bin" ]]; then
        pkill -f "$bin" 2>/dev/null || true
    fi
}

stop_strategy() {
    local quiet="${1:-}"
    _stop_by_pidfile
    firewall_clear quiet
    rm -f "$PIDFILE" "$RUN_DIR/current_strategy"
    [[ "$quiet" == "quiet" ]] || ok "Zapret остановлен."
    return 0
}

start_strategy() {
    local file="$1"
    local mode="${2:-background}"

    require_root
    ensure_dirs
    create_user_lists || die "Не удалось подготовить каталог списков ($LISTS)."
    build_strategy_args "$file"

    if is_running; then
        info "Останавливаю уже запущенный экземпляр..."
        stop_strategy quiet
    fi

    local label
    label="$(strategy_label "$(basename "$file")")"

    info "Настраиваю firewall (TCP: $STRATEGY_TCP_PORTS; UDP: $STRATEGY_UDP_PORTS; iface: $interface)..."
    if ! firewall_setup "$STRATEGY_TCP_PORTS" "$STRATEGY_UDP_PORTS" "$interface"; then
        firewall_clear quiet
        die "Не удалось настроить firewall. Проверьте вывод выше и запустите ./zapret.sh diagnostics."
    fi

    printf '%s\n' "$label" > "$RUN_DIR/current_strategy"
    chmod 644 "$RUN_DIR/current_strategy" 2>/dev/null || true

    if [[ "$mode" == "foreground" ]]; then
        info "Запускаю nfqws в foreground (стратегия: $label)..."
        "$NFQWS_BIN" "${NFQWS_ARGS[@]}" &
        local child=$!
        local rc=0

        cleanup_fg() {
            kill "$child" 2>/dev/null || true
            wait "$child" 2>/dev/null || true
            firewall_clear quiet
            rm -f "$PIDFILE" "$RUN_DIR/current_strategy"
        }
        trap cleanup_fg INT TERM

        wait "$child" || rc=$?
        cleanup_fg
        trap - INT TERM
        return "$rc"
    fi

    : > "$LOGFILE"
    chmod 644 "$LOGFILE" 2>/dev/null || true
    nohup "$NFQWS_BIN" "${NFQWS_ARGS[@]}" >>"$LOGFILE" 2>&1 &
    local child=$!
    sleep 1

    if ! kill -0 "$child" 2>/dev/null; then
        firewall_clear quiet
        rm -f "$PIDFILE" "$RUN_DIR/current_strategy"
        err "nfqws завершился сразу после запуска. Лог: $LOGFILE"
        tail -n 20 "$LOGFILE" >&2 2>/dev/null || true
        return 1
    fi

    if [[ ! -s "$PIDFILE" ]]; then
        printf '%s\n' "$child" > "$PIDFILE"
    fi
    chmod 644 "$PIDFILE" 2>/dev/null || true

    ok "Zapret запущен. Стратегия: $label, PID: $(cat "$PIDFILE" 2>/dev/null)"
    info "Лог: $LOGFILE"
    return 0
}

restart_strategy() {
    local file="$1"
    stop_strategy quiet
    sleep 0.3
    start_strategy "$file" background
}
