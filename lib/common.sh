#!/usr/bin/env bash

[[ -n "${_COMMON_SH_LOADED:-}" ]] && return 0
_COMMON_SH_LOADED=1

CODE_ROOT="${CODE_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)}"
ROOT="${ROOT:-$CODE_ROOT}"
DATA_ROOT="${ZAPRET_DATA_DIR:-$ROOT}"
BIN="$CODE_ROOT/bin"
UTILS_DIR="$DATA_ROOT/utils"
LISTS="$DATA_ROOT/lists"
CONF_FILE="$DATA_ROOT/conf.env"
PRIV_WRAPPER="${PRIV_WRAPPER:-/usr/local/sbin/zapret-linux}"
PRIV_CODE_ROOT="${PRIV_CODE_ROOT:-/usr/local/lib/zapret-linux}"
SUDOERS_FILE="${SUDOERS_FILE:-/etc/sudoers.d/zapret-linux}"
DOAS_CONF="${DOAS_CONF:-/etc/doas.conf}"

if [[ $EUID -ne 0 && -d "$PRIV_CODE_ROOT/strategies" && -r "$PRIV_CODE_ROOT/strategies" ]]; then
    STRATEGIES_DIR="$PRIV_CODE_ROOT/strategies"
else
    STRATEGIES_DIR="$CODE_ROOT/strategies"
fi

RUN_DIR="${ZAPRET_RUN_DIR:-/run/zapret-linux}"
LOG_DIR="${ZAPRET_LOG_DIR:-/var/log/zapret-linux}"
case "$RUN_DIR" in /*) ;; *) RUN_DIR="/run/zapret-linux" ;; esac
case "$LOG_DIR" in /*) ;; *) LOG_DIR="/var/log/zapret-linux" ;; esac
PIDFILE="$RUN_DIR/zapret.pid"
LOGFILE="$LOG_DIR/zapret.log"
TEST_RESULTS="$LOG_DIR/test-results.txt"

DATA_OWNER="${ZAPRET_DATA_OWNER:-${SUDO_USER:-${DOAS_USER:-}}}"

QNUM="${QNUM:-200}"
FWMARK="${FWMARK:-0x40000000}"
DEBUG="${DEBUG:-0}"
ZAPRET_VERSION="${ZAPRET_VERSION:-1.0.0}"
if [[ -f "$ROOT/VERSION" ]]; then
    ZAPRET_VERSION="$(head -n1 "$ROOT/VERSION" 2>/dev/null | tr -d '\r' || true)"
    [[ -n "$ZAPRET_VERSION" ]] || ZAPRET_VERSION="1.0.0"
fi
UPSTREAM_NFQWS_VERSION="${UPSTREAM_NFQWS_VERSION:-v72.13}"
SERVICE_NAME="${SERVICE_NAME:-zapret-linux}"
[[ "$SERVICE_NAME" =~ ^[A-Za-z0-9_@.-]+$ ]] || SERVICE_NAME="zapret-linux"

version_channel() {
    local v="${1:-$ZAPRET_VERSION}" pre
    if [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "stable"
        return 0
    fi
    pre="${v#*-}"
    if [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.(.+)$ ]]; then
        pre="${BASH_REMATCH[1]}"
    fi
    case "${pre,,}" in
        alpha*|a[0-9]*) echo "alpha" ;;
        beta*|b[0-9]*)  echo "beta" ;;
        rc*)            echo "rc" ;;
        test*|t[0-9]*)  echo "test" ;;
        dev*)           echo "dev" ;;
        *)              echo "prerelease" ;;
    esac
}

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    RED=$'\033[0;31m'
    GREEN=$'\033[0;32m'
    YELLOW=$'\033[1;33m'
    BLUE=$'\033[0;34m'
    CYAN=$'\033[0;36m'
    BOLD=$'\033[1m'
    NC=$'\033[0m'
else
    RED=''; GREEN=''; YELLOW=''; BLUE=''; CYAN=''; BOLD=''; NC=''
fi

info() { printf '%s[*]%s %s\n' "$CYAN" "$NC" "$*"; }
ok()   { printf '%s[+]%s %s\n' "$GREEN" "$NC" "$*"; }
warn() { printf '%s[!]%s %s\n' "$YELLOW" "$NC" "$*" >&2; }
err()  { printf '%s[x]%s %s\n' "$RED" "$NC" "$*" >&2; }
die()  { err "$*"; exit 1; }

debug_log() {
    [[ "${DEBUG:-0}" == "1" ]] && printf '%s[debug]%s %s\n' "$BLUE" "$NC" "$*" >&2
    return 0
}

is_root() { [[ $EUID -eq 0 ]]; }

require_root() {
    if is_root; then
        return 0
    fi

    local wrapper="${PRIV_WRAPPER:-/usr/local/sbin/zapret-linux}" rc=0
    if [[ -x "$wrapper" ]] && command -v sudo >/dev/null 2>&1; then
        if sudo -n "$wrapper" version >/dev/null 2>&1; then
            sudo -n "$wrapper" "${ORIG_ARGS[@]}"
            rc=$?
            [[ "$rc" -ne 126 ]] && exit "$rc"
        fi
    fi
    if [[ -x "$wrapper" ]] && command -v doas >/dev/null 2>&1; then
        if doas -n "$wrapper" version >/dev/null 2>&1; then
            doas -n "$wrapper" "${ORIG_ARGS[@]}"
            rc=$?
            [[ "$rc" -ne 126 ]] && exit "$rc"
        fi
    fi

    if command -v sudo >/dev/null 2>&1; then
        exec sudo -- "$SELF" "${ORIG_ARGS[@]}"
    elif command -v doas >/dev/null 2>&1; then
        exec doas -- "$SELF" "${ORIG_ARGS[@]}"
    fi
    die "Требуются права root. Запустите через sudo."
}

priv_run() {
    if is_root; then
        "$SELF" "$@"
        return $?
    fi

    local wrapper="${PRIV_WRAPPER:-/usr/local/sbin/zapret-linux}"
    if [[ -x "$wrapper" ]] && have sudo && sudo -n "$wrapper" version >/dev/null 2>&1; then
        sudo -n "$wrapper" "$@"
        return $?
    fi
    if [[ -x "$wrapper" ]] && have doas && doas -n "$wrapper" version >/dev/null 2>&1; then
        doas -n "$wrapper" "$@"
        return $?
    fi
    if have sudo; then
        sudo -- "$SELF" "$@"
        return $?
    fi
    if have doas; then
        doas -- "$SELF" "$@"
        return $?
    fi
    err "Для этого действия нужны права root, но sudo/doas не найдены."
    return 1
}

run_as_data_owner() {
    if [[ $EUID -eq 0 && -n "${DATA_OWNER:-}" && "${DATA_OWNER}" != "root" ]]; then
        if have runuser; then
            runuser -u "$DATA_OWNER" -- "$@"
            return $?
        fi
        if have sudo; then
            sudo -u "$DATA_OWNER" -- "$@"
            return $?
        fi
        warn "Не удалось понизить права до '$DATA_OWNER' (нет runuser/sudo)."
        return 1
    fi
    "$@"
}

edit_user_file() {
    local file="$1"
    local editor="${EDITOR:-nano}"
    [[ -L "$file" ]] && die "Отказ: $file — символическая ссылка."
    have "$editor" || editor="vi"
    run_as_data_owner "$editor" "$file"
}

have() { command -v "$1" >/dev/null 2>&1; }

ensure_dirs() {
    if [[ -L "$RUN_DIR" || -L "$LOG_DIR" ]]; then
        die "Отказ: $RUN_DIR или $LOG_DIR — символическая ссылка."
    fi
    mkdir -p "$RUN_DIR" "$LOG_DIR" 2>/dev/null || true
    if is_root; then
        chmod 755 "$RUN_DIR" "$LOG_DIR" 2>/dev/null || true
    fi
}

data_chown() {
    [[ $EUID -eq 0 ]] || return 0
    [[ -n "${DATA_OWNER:-}" && "${DATA_OWNER}" != "root" ]] || return 0
    local group
    group="$(id -gn -- "$DATA_OWNER" 2>/dev/null || true)"
    [[ -n "$group" ]] || group="$DATA_OWNER"
    chown -h "$DATA_OWNER:$group" "$@" 2>/dev/null || true
}

create_user_lists() {
    if [[ -L "$LISTS" ]]; then
        err "Отказ: $LISTS — символическая ссылка."
        return 1
    fi
    mkdir -p "$LISTS" || return 1
    local f
    for f in list-exclude-user.txt; do
        if [[ ! -f "$LISTS/$f" || -L "$LISTS/$f" ]]; then
            [[ -L "$LISTS/$f" ]] && rm -f "$LISTS/$f"
            cat > "$LISTS/$f" <<'EOF'
EOF
            data_chown "$LISTS/$f"
        fi
    done
    if [[ ! -f "$LISTS/ipset-exclude-user.txt" || -L "$LISTS/ipset-exclude-user.txt" ]]; then
        [[ -L "$LISTS/ipset-exclude-user.txt" ]] && rm -f "$LISTS/ipset-exclude-user.txt"
        cat > "$LISTS/ipset-exclude-user.txt" <<'EOF'
203.0.113.113/32
EOF
        data_chown "$LISTS/ipset-exclude-user.txt"
    fi
    for f in list-general-user.txt list-google-user.txt list-discord-user.txt; do
        if [[ ! -f "$LISTS/$f" || -L "$LISTS/$f" ]]; then
            [[ -L "$LISTS/$f" ]] && rm -f "$LISTS/$f"
            printf '# AUTO-GENERATED by zapret.sh services sync\n' > "$LISTS/$f"
            data_chown "$LISTS/$f"
        fi
    done
    find "$LISTS" -maxdepth 1 -type f -name '*.txt' -exec chmod 644 {} + 2>/dev/null || true
    data_chown "$LISTS" 2>/dev/null || true
}

_config_trim() {
    local v="${1:-}"
    v="${v#"${v%%[![:space:]]*}"}"
    v="${v%"${v##*[![:space:]]}"}"
    printf '%s' "$v"
}

_config_strip_quotes() {
    local v="${1:-}"
    if [[ "$v" == \"*\" && "$v" == *\" ]]; then
        v="${v#\"}"; v="${v%\"}"
    elif [[ "$v" == \'*\' && "$v" == *\' ]]; then
        v="${v#\'}"; v="${v%\'}"
    fi
    printf '%s' "$v"
}

load_config() {
    strategy="general"
    interface="any"
    gamefiltertcp="false"
    gamefilterudp="false"
    firewall_backend="auto"
    ipset_mode="loaded"

    local line key value
    if [[ -L "$CONF_FILE" ]]; then
        warn "Отказ: $CONF_FILE — символическая ссылка. Использую значения по умолчанию."
        return 0
    fi
    if [[ -f "$CONF_FILE" && ! -d "$CONF_FILE" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line%$'\r'}"
            [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
            [[ "$line" == *=* ]] || continue
            key="$(_config_trim "${line%%=*}")"
            value="$(_config_trim "${line#*=}")"
            value="$(_config_strip_quotes "$value")"
            value="$(_config_trim "${value%%[[:space:]]#*}")"
            case "$key" in
                strategy)
                    [[ "$value" =~ ^[A-Za-z0-9._-]+$ ]] && strategy="$value"
                    ;;
                interface)
                    [[ "$value" =~ ^[A-Za-z0-9_.:@+-]+$ ]] && interface="$value"
                    ;;
                gamefiltertcp|gamefilterudp)
                    printf -v "$key" '%s' "$value"
                    ;;
                firewall_backend)
                    case "$value" in
                        auto|nftables|nft|iptables) firewall_backend="$value" ;;
                    esac
                    ;;
                ipset_mode)
                    case "$value" in
                        loaded|none|any) ipset_mode="$value" ;;
                    esac
                    ;;
            esac
        done < "$CONF_FILE"
    fi

    [[ "$strategy" =~ ^[A-Za-z0-9._-]+$ ]] || strategy="general"
    [[ "$interface" =~ ^[A-Za-z0-9_.:@+-]+$ ]] || interface="any"
    case "${firewall_backend,,}" in
        auto|"") firewall_backend="auto" ;;
        nftables|nft) firewall_backend="nftables" ;;
        iptables) firewall_backend="iptables" ;;
        *) firewall_backend="auto" ;;
    esac
    case "${ipset_mode,,}" in
        loaded|none|any) ipset_mode="${ipset_mode,,}" ;;
        *) ipset_mode="loaded" ;;
    esac
    case "${gamefiltertcp,,}" in 1|true|yes|on) gamefiltertcp="true" ;; *) gamefiltertcp="false" ;; esac
    case "${gamefilterudp,,}" in 1|true|yes|on) gamefilterudp="true" ;; *) gamefilterudp="false" ;; esac
}

save_config() {
    if [[ -L "$CONF_FILE" ]]; then
        die "Отказ: $CONF_FILE — символическая ссылка. Удалите её и повторите."
    fi
    if [[ -d "$CONF_FILE" ]]; then
        die "Отказ: $CONF_FILE — каталог."
    fi

    local tmp
    if [[ $EUID -eq 0 ]]; then
        mkdir -p "$RUN_DIR" 2>/dev/null || true
        tmp="$(mktemp "$RUN_DIR/conf.XXXXXX")" || die "Не удалось создать временный файл для $CONF_FILE"
    else
        tmp="$(mktemp "$CONF_FILE.XXXXXX")" || die "Не удалось создать временный файл рядом с $CONF_FILE"
    fi
    cat > "$tmp" <<EOF
strategy=${strategy:-general}
interface=${interface:-any}
gamefiltertcp=${gamefiltertcp:-false}
gamefilterudp=${gamefilterudp:-false}
firewall_backend=${firewall_backend:-auto}
ipset_mode=${ipset_mode:-loaded}
EOF
    chmod 644 "$tmp" 2>/dev/null || true
    if [[ $EUID -eq 0 ]]; then
        cp --remove-destination "$tmp" "$CONF_FILE" || { rm -f "$tmp"; die "Не удалось записать $CONF_FILE"; }
        rm -f "$tmp"
    else
        mv -f "$tmp" "$CONF_FILE" || { rm -f "$tmp"; die "Не удалось записать $CONF_FILE"; }
    fi
    data_chown "$CONF_FILE"
}

show_config() {
    if [[ -L "$CONF_FILE" ]]; then
        warn "Отказ: $CONF_FILE — символическая ссылка."
        return 1
    fi
    if [[ -f "$CONF_FILE" ]]; then
        cat "$CONF_FILE"
    else
        warn "Файл конфигурации $CONF_FILE ещё не создан (используются значения по умолчанию)."
    fi
}

read_game_filter() {
    GAME_TCP=12
    GAME_UDP=12
    GAME_TCP_PORTS=""
    GAME_UDP_PORTS=""

    if [[ "${gamefiltertcp:-false}" == "true" ]]; then
        GAME_TCP="1024-65535"
        GAME_TCP_PORTS=",1024-65535"
    fi
    if [[ "${gamefilterudp:-false}" == "true" ]]; then
        GAME_UDP="1024-65535"
        GAME_UDP_PORTS=",1024-65535"
    fi
}

game_filter_mode() {
    if [[ "${gamefiltertcp:-false}" == "true" && "${gamefilterudp:-false}" == "true" ]]; then
        echo "all"
    elif [[ "${gamefiltertcp:-false}" == "true" ]]; then
        echo "tcp"
    elif [[ "${gamefilterudp:-false}" == "true" ]]; then
        echo "udp"
    else
        echo "off"
    fi
}

get_strategies() {
    [[ -d "$STRATEGIES_DIR" ]] || return 0
    local f
    for f in "$STRATEGIES_DIR"/*.conf "$STRATEGIES_DIR"/*.bat; do
        [[ -f "$f" && ! -L "$f" ]] || continue
        basename "$f"
    done | sort
}

strategy_label() {
    local n="$1"
    n="${n%.conf}"
    n="${n%.bat}"
    printf '%s' "$n"
}

normalize_strategy() {
    local s="$1" f base real root
    [[ -n "$s" ]] || return 1

    [[ "$s" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 1
    [[ "$s" != *..* ]] || return 1

    root="$(readlink -f -- "$STRATEGIES_DIR" 2>/dev/null)" || return 1

    if [[ -f "$STRATEGIES_DIR/$s" && ! -L "$STRATEGIES_DIR/$s" ]]; then
        real="$(readlink -f -- "$STRATEGIES_DIR/$s" 2>/dev/null)" || return 1
        [[ "$real" == "$root"/* ]] || return 1
        printf '%s\n' "$s"
        return 0
    fi

    while IFS= read -r f; do
        base="${f%.conf}"; base="${base%.bat}"
        if [[ "${base,,}" == "${s,,}" ]]; then
            printf '%s\n' "$f"
            return 0
        fi
    done < <(get_strategies)

    return 1
}

list_strategies() {
    local f i=1
    while IFS= read -r f; do
        printf '  %2d. %s\n' "$i" "$(strategy_label "$f")"
        ((i++))
    done < <(get_strategies)
}

detect_arch() {
    local m
    m="$(uname -m)"
    case "$m" in
        x86_64|amd64)          echo "x86_64" ;;
        aarch64|arm64)         echo "aarch64" ;;
        armv7l|armv7*|armv6*)  echo "armv7l" ;;
        i386|i486|i586|i686)   echo "i386" ;;
        *)                     echo "$m" ;;
    esac
}

find_nfqws() {
    local arch candidate
    arch="$(detect_arch)"
    if [[ "$arch" == "i386" ]]; then
        err "32-битный x86 не поддерживается. Доступны x86_64, aarch64 и armv7l."
        return 1
    fi
    local -a candidates=("$BIN/nfqws-$arch")
    [[ "$arch" == "x86_64" ]] && candidates+=("$BIN/nfqws")
    for candidate in "${candidates[@]}"; do
        [[ -f "$candidate" ]] || continue
        if [[ ! -x "$candidate" ]]; then
            chmod +x "$candidate" 2>/dev/null || true
        fi
        if [[ -x "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

nfqws_version() {
    local b
    b="$(find_nfqws 2>/dev/null)" || return 1
    "$b" --version 2>&1 | head -n1
}

pid_alive() {
    local pid="${1:-}"
    [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    if kill -0 "$pid" 2>/dev/null; then
        return 0
    fi
    have ps && ps -p "$pid" >/dev/null 2>&1
}

current_pid() {
    [[ -f "$PIDFILE" ]] && cat "$PIDFILE" 2>/dev/null || true
}

is_running() {
    local pid
    pid="$(current_pid)"
    if pid_alive "$pid"; then
        if [[ ! -r "/proc/$pid/cmdline" ]] || \
           tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q 'nfqws'; then
            return 0
        fi
    fi
    local bin=""
    bin="$(find_nfqws 2>/dev/null || true)"
    if [[ -n "$bin" ]] && pgrep -f "$bin" >/dev/null 2>&1; then
        return 0
    fi
    [[ -n "${PRIV_CODE_ROOT:-}" ]] && pgrep -f "$PRIV_CODE_ROOT/bin/nfqws" >/dev/null 2>&1
}

current_strategy_name() {
    [[ -f "$RUN_DIR/current_strategy" ]] && cat "$RUN_DIR/current_strategy" 2>/dev/null || true
}

check_runtime_deps() {
    command -v bash >/dev/null 2>&1 || die "Не найден bash."
    if ! find_nfqws >/dev/null 2>&1; then
        die "Не найден исполняемый файл nfqws в $BIN. Запустите ./install.sh или ./zapret.sh install-deps."
    fi
    if ! have nft && ! have iptables; then
        die "Не найден nftables или iptables. Установите: ./zapret.sh install-deps"
    fi
    if ! have curl; then
        warn "curl не найден — тесты и обновление списков будут недоступны."
    fi
}
