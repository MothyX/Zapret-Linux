#!/usr/bin/env bash

SELF="$(readlink -f -- "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
ROOT="$(cd -- "$(dirname -- "$SELF")" && pwd -P)"
ORIG_ARGS=("$@")

usage() {
    cat <<'EOF'
Zapret-Linux — удаление

Использование:
  sudo ./uninstall.sh              остановить, убрать сервис/симлинк/hosts
  sudo ./uninstall.sh --purge      + удалить каталог проекта
  sudo ./uninstall.sh --purge --yes

Опции:
  --purge      Удалить каталог проекта
  --yes, -y    Не спрашивать подтверждение
  -h, --help   Справка
EOF
}

PURGE=0
YES=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --purge) PURGE=1; shift ;;
        --yes|-y) YES=1; shift ;;
        -h|--help)
            usage
            exit 0 ;;
        *) echo "Неизвестный параметр: $1" >&2; exit 1 ;;
    esac
done

if [[ $EUID -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
        exec sudo -- "$SELF" "${ORIG_ARGS[@]}"
    elif command -v doas >/dev/null 2>&1; then
        exec doas -- "$SELF" "${ORIG_ARGS[@]}"
    fi
    echo "Требуются права root." >&2
    exit 1
fi

SERVICE_NAME="zapret-linux"

echo "[*] Останавливаю Zapret..."
if command -v systemctl >/dev/null 2>&1; then
    systemctl stop "$SERVICE_NAME" >/dev/null 2>&1 || true
fi
[[ -x "$ROOT/zapret.sh" ]] && "$ROOT/zapret.sh" stop >/dev/null 2>&1 || true

if [[ -f "/etc/systemd/system/$SERVICE_NAME.service" ]]; then
    echo "[*] Удаляю systemd-сервис..."
    systemctl disable "$SERVICE_NAME" >/dev/null 2>&1 || true
    rm -f "/etc/systemd/system/$SERVICE_NAME.service"
    systemctl daemon-reload >/dev/null 2>&1 || true
fi

if [[ -L /usr/local/bin/zapret ]]; then
    local_target="$(readlink -f /usr/local/bin/zapret 2>/dev/null || true)"
    if [[ "$local_target" == "$ROOT/zapret.sh" || -z "$local_target" ]]; then
        rm -f /usr/local/bin/zapret
        echo "[*] Симлинк /usr/local/bin/zapret удалён."
    fi
fi

if [[ -x "$ROOT/zapret.sh" ]]; then
    "$ROOT/zapret.sh" hosts remove >/dev/null 2>&1 || true
    "$ROOT/zapret.sh" desktop remove >/dev/null 2>&1 || true
    "$ROOT/zapret.sh" permissions remove >/dev/null 2>&1 || true
else
    rm -f /etc/sudoers.d/zapret-linux /usr/local/sbin/zapret-linux
    rm -rf /usr/local/lib/zapret-linux
    echo "[!] Скрипт недоступен — удалены стандартные пути sudoers/wrapper/root-копии." >&2
fi

if [[ "$PURGE" == "1" ]]; then
    echo
    echo "ВНИМАНИЕ: будет удалён каталог $ROOT"
    if [[ "$YES" != "1" ]]; then
        read -r -p "Продолжить? [y/N]: " ans
        [[ "$ans" =~ ^[YyДд] ]] || { echo "Отменено."; exit 0; }
    fi
    case "$ROOT" in
        /|/usr|/usr/local|/etc|/home|/root|"$HOME"|/var|/boot|/srv|/opt|/bin|/sbin|/lib|/lib32|/lib64|/proc|/sys|/dev)
            echo "Отказ: небезопасный путь $ROOT" >&2
            exit 1 ;;
    esac
    if [[ ! -f "$ROOT/zapret.sh" || ! -f "$ROOT/lib/common.sh" || ! -f "$ROOT/VERSION" ]]; then
        echo "Отказ: $ROOT не похож на каталог Zapret-Linux." >&2
        exit 1
    fi
    cd / || exit 1
    if ! rm -rf -- "$ROOT"; then
        echo "Ошибка: не удалось удалить $ROOT" >&2
        exit 1
    fi
    rm -rf -- /var/log/zapret-linux /run/zapret-linux
    rm -f -- /etc/hosts.zapret.bak
    echo "[+] Каталог удалён."
else
    echo "[+] Завершено. Каталог проекта сохранён: $ROOT"
    echo "    Для полного удаления: sudo ./uninstall.sh --purge"
fi
