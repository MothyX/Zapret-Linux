#!/usr/bin/env bash

[[ -n "${_TEST_SH_LOADED:-}" ]] && return 0
_TEST_SH_LOADED=1

TEST_TARGETS_FILE="${TEST_TARGETS_FILE:-$UTILS_DIR/targets.txt}"
TEST_QUIC="${TEST_QUIC:-0}"
TEST_LIMIT="${TEST_LIMIT:-0}"

TEST_NAMES=()
TEST_URLS=()
LAST_SCORE=0
LAST_TOTAL=0
BEST_STRATEGY=""
BEST_SCORE=-1

curl_http3_supported() {
    have curl || return 1
    curl --version 2>/dev/null | grep -qi 'HTTP3'
}

load_targets() {
    local file="${1:-$TEST_TARGETS_FILE}"
    TEST_NAMES=()
    TEST_URLS=()

    if [[ -L "$file" ]]; then
        warn "Файл целей — символическая ссылка, игнорирую: $file"
        TEST_NAMES=("Discord" "YouTube" "Google")
        TEST_URLS=("https://discord.com" "https://www.youtube.com" "https://www.google.com")
        return 0
    fi
    if [[ ! -f "$file" ]]; then
        warn "Файл целей не найден: $file — использую встроенный список."
        TEST_NAMES=("Discord" "YouTube" "Google")
        TEST_URLS=("https://discord.com" "https://www.youtube.com" "https://www.google.com")
        return 0
    fi

    local line name value
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "$line" =~ ^[[:space:]]*# ]] && continue
        [[ -z "${line//[[:space:]]/}" ]] && continue
        if [[ "$line" =~ ^[[:space:]]*([A-Za-z0-9_]+)[[:space:]]*=[[:space:]]*\"([^\"]+)\" ]]; then
            name="${BASH_REMATCH[1]}"
            value="${BASH_REMATCH[2]}"
            [[ "$value" == PING:* ]] && continue
            [[ "$value" =~ ^https?://[^[:space:]]+$ ]] || continue
            TEST_NAMES+=("$name")
            TEST_URLS+=("$value")
        fi
    done < "$file"

    if [[ "${#TEST_URLS[@]}" -eq 0 ]]; then
        TEST_NAMES=("Discord" "YouTube" "Google")
        TEST_URLS=("https://discord.com" "https://www.youtube.com" "https://www.google.com")
    fi

    if [[ "${TEST_LIMIT:-0}" -gt 0 && "${#TEST_URLS[@]}" -gt "$TEST_LIMIT" ]]; then
        TEST_NAMES=("${TEST_NAMES[@]:0:$TEST_LIMIT}")
        TEST_URLS=("${TEST_URLS[@]:0:$TEST_LIMIT}")
    fi
}

_check_url() {
    local url="$1"
    local code

    local -a args=(
        -s -o /dev/null -L --compressed
        --connect-timeout 4 --max-time 8
        -w '%{http_code}'
    )
    if [[ "$TEST_QUIC" == "1" ]]; then
        args+=(--http3)
    fi

    code="$(curl "${args[@]}" -- "$url" 2>/dev/null)"
    [[ $? -eq 0 ]] || return 1

    case "$code" in
        2??|3??|403|404|405|429) return 0 ;;
        *) return 1 ;;
    esac
}

run_checks() {
    local verbose="${1:-0}"
    local i ok=0 total="${#TEST_URLS[@]}"

    for i in "${!TEST_URLS[@]}"; do
        if _check_url "${TEST_URLS[$i]}"; then
            ((ok++))
            [[ "$verbose" == "1" ]] && printf '    %s[+]%s %s\n' "$GREEN" "$NC" "${TEST_NAMES[$i]}"
        else
            [[ "$verbose" == "1" ]] && printf '    %s[-]%s %s\n' "$RED" "$NC" "${TEST_NAMES[$i]}"
        fi
    done

    LAST_SCORE=$ok
    LAST_TOTAL=$total
    return 0
}

_service_was_active() {
    have systemctl || return 1
    systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null
}

test_one() {
    local file="$1"
    local verbose="${2:-0}"
    local name
    name="$(strategy_label "$(basename "$file")")"

    info "Тестирую: $name"
    if ! start_strategy "$file" background >/dev/null 2>&1; then
        err "  не удалось запустить стратегию"
        LAST_SCORE=0
        LAST_TOTAL="${#TEST_URLS[@]}"
        return 1
    fi

    sleep 1.5
    run_checks "$verbose"
    stop_strategy quiet >/dev/null 2>&1

    if [[ "$LAST_SCORE" -eq "$LAST_TOTAL" ]]; then
        ok "  $name: $LAST_SCORE/$LAST_TOTAL"
    elif [[ "$LAST_SCORE" -gt 0 ]]; then
        warn "  $name: $LAST_SCORE/$LAST_TOTAL"
    else
        err "  $name: 0/$LAST_TOTAL"
    fi
    return 0
}

test_all() {
    local quiet="${1:-0}"
    local service_active=0
    local -a results=()
    local file name

    BEST_SCORE=-1
    BEST_STRATEGY=""

    load_targets "$TEST_TARGETS_FILE"
    info "Целей: ${#TEST_URLS[@]}, стратегий: $(get_strategies | wc -l)"

    if _service_was_active; then
        service_active=1
        info "Останавливаю systemd-сервис на время тестов..."
        systemctl stop "$SERVICE_NAME" >/dev/null 2>&1 || true
        sleep 0.5
    fi

    trap 'stop_strategy quiet >/dev/null 2>&1 || true; if [[ "$service_active" == "1" ]]; then systemctl start "$SERVICE_NAME" >/dev/null 2>&1 || true; fi; exit 130' INT TERM

    stop_strategy quiet >/dev/null 2>&1 || true

    : > "$TEST_RESULTS"
    {
        echo "# Zapret-Linux test results"
        echo "# $(date '+%Y-%m-%d %H:%M:%S')"
        echo "# targets: $TEST_TARGETS_FILE"
        echo "# quic: $TEST_QUIC"
        echo
    } >> "$TEST_RESULTS"

    local total_strategies=0 current=0
    total_strategies="$(get_strategies | wc -l)"

    while IFS= read -r file; do
        ((current++))
        name="$(strategy_label "$file")"

        if [[ "$quiet" != "1" ]]; then
            printf '\n%s[%d/%d]%s %s\n' "$BOLD" "$current" "$total_strategies" "$NC" "$name"
        fi

        if test_one "$STRATEGIES_DIR/$file" 0; then
            results+=("$LAST_SCORE|$name")
            printf '%s|%s|%s\n' "$LAST_SCORE" "$LAST_TOTAL" "$name" >> "$TEST_RESULTS"
            if [[ "$LAST_SCORE" -gt 0 && "$LAST_SCORE" -gt "$BEST_SCORE" ]]; then
                BEST_SCORE="$LAST_SCORE"
                BEST_STRATEGY="$name"
            fi
        else
            results+=("0|$name")
            printf '0|%s|%s\n' "${#TEST_URLS[@]}" "$name" >> "$TEST_RESULTS"
        fi
    done < <(get_strategies)

    if [[ "$service_active" == "1" ]]; then
        info "Возвращаю systemd-сервис обратно..."
        systemctl start "$SERVICE_NAME" >/dev/null 2>&1 || warn "Не удалось запустить сервис обратно."
    fi
    trap - INT TERM

    echo
    info "Итоги (лучшие сверху):"
    printf '%s\n' "${results[@]}" | sort -t'|' -k1,1nr | head -n 10 | \
        while IFS='|' read -r score name; do
            printf '  %3s  %s\n' "$score" "$name"
        done

    echo
    info "Полные результаты: $TEST_RESULTS"
    if [[ -n "$BEST_STRATEGY" ]]; then
        ok "Лучшая стратегия: $BEST_STRATEGY ($BEST_SCORE/${#TEST_URLS[@]})"
    fi
}

tune_strategies() {
    local input domains quic_ans apply
    local tmp_targets=""
    local i=0 d

    echo "Автоподбор стратегий Zapret-Linux"
    echo "Перед тестом желательно отключить другие средства обхода блокировок."
    echo
    read -r -p "Домены через пробел (Enter — стандартный список): " input
    read -r -p "Проверять QUIC/HTTP3? [y/N]: " quic_ans

    if [[ "$quic_ans" =~ ^[YyДд] ]]; then
        if curl_http3_supported; then
            TEST_QUIC=1
        else
            warn "Ваш curl не поддерживает HTTP3 — проверка QUIC пропущена."
            TEST_QUIC=0
        fi
    else
        TEST_QUIC=0
    fi

    if [[ -n "${input// /}" ]]; then
        tmp_targets="$(mktemp)"
        local -a domain_arr=()
        read -r -a domain_arr <<< "$input"
        for d in "${domain_arr[@]}"; do
            d="${d//\"/}"
            [[ "$d" == http* ]] || d="https://$d"
            ((i++))
            printf 'User_%d = "%s"\n' "$i" "$d" >> "$tmp_targets"
        done
        TEST_TARGETS_FILE="$tmp_targets"
    fi

    test_all 0

    if [[ -n "$tmp_targets" ]]; then
        rm -f "$tmp_targets"
    fi

    if [[ -n "$BEST_STRATEGY" ]]; then
        echo
        read -r -p "Применить '$BEST_STRATEGY' и сохранить в conf.env? [Y/n]: " apply
        if [[ ! "$apply" =~ ^[NnНн] ]]; then
            local file
            file="$(normalize_strategy "$BEST_STRATEGY")" || { err "Стратегия не найдена."; return 1; }
            strategy="$BEST_STRATEGY"
            save_config
            ok "Сохранено: strategy=$BEST_STRATEGY"
            if service_is_active; then
                info "Перезапускаю systemd-сервис с новой стратегией..."
                systemctl restart "$SERVICE_NAME" >/dev/null 2>&1 || warn "Не удалось перезапустить сервис."
            elif is_running; then
                info "Перезапускаю с новой стратегией..."
                restart_strategy "$STRATEGIES_DIR/$file"
            fi
        fi
    fi
}
