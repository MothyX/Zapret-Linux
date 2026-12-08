#!/usr/bin/env bash
set -o pipefail

SELF="$(readlink -f -- "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
ROOT="$(cd -- "$(dirname -- "$SELF")" && pwd -P)"
ORIG_ARGS=("$@")

PREFIX=""
STRATEGY=""
DO_SERVICE=0
DO_DEPS=1
DO_SYMLINK=1
DO_DESKTOP=1
DO_PERMISSIONS=1

usage() {
    cat <<'EOF'
Zapret-Linux — установка

Использование:
  sudo ./install.sh                     подготовка + ярлык + запуск без пароля
  sudo ./install.sh --service           + systemd-сервис и запуск
  sudo ./install.sh --prefix /opt/zapret-linux --service --strategy general

Опции:
  --prefix DIR       Скопировать проект в DIR и работать с копией
  --strategy NAME    Сохранить стратегию в conf.env
  --service          Установить и запустить systemd-сервис
  --no-deps          Не устанавливать пакеты nftables/curl
  --no-symlink       Не создавать /usr/local/bin/zapret
  --desktop          Создать ярлык на рабочем столе (по умолчанию)
  --no-desktop       Не создавать ярлык на рабочем столе
  --permissions      Настроить запуск без пароля (по умолчанию)
  --no-permissions   Не настраивать запуск без пароля sudo
  -h, --help         Справка
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --prefix)
            [[ -n "${2:-}" ]] || { echo "Не указан каталог для --prefix" >&2; exit 1; }
            PREFIX="$2"; shift 2 ;;
        --strategy)
            [[ -n "${2:-}" ]] || { echo "Не указана стратегия" >&2; exit 1; }
            STRATEGY="$2"; shift 2 ;;
        --service) DO_SERVICE=1; shift ;;
        --no-deps) DO_DEPS=0; shift ;;
        --no-symlink) DO_SYMLINK=0; shift ;;
        --desktop) DO_DESKTOP=1; shift ;;
        --no-desktop) DO_DESKTOP=0; shift ;;
        --permissions) DO_PERMISSIONS=1; shift ;;
        --no-permissions) DO_PERMISSIONS=0; shift ;;
        -h|--help)
            usage
            exit 0 ;;
        *)
            echo "Неизвестный параметр: $1" >&2
            exit 1 ;;
    esac
done

if [[ $EUID -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
        exec sudo -- "$SELF" "${ORIG_ARGS[@]}"
    elif command -v doas >/dev/null 2>&1; then
        exec doas -- "$SELF" "${ORIG_ARGS[@]}"
    fi
    echo "Требуются права root. Запустите через sudo." >&2
    exit 1
fi

if [[ -n "$PREFIX" ]]; then
    case "$PREFIX" in
        /*) ;;
        *) echo "Ошибка: --prefix должен быть абсолютным путём." >&2; exit 1 ;;
    esac
    prefix_real="$(readlink -m -- "$PREFIX")" || exit 1
    root_real="$(readlink -f -- "$ROOT")" || exit 1
    case "$prefix_real" in
        /|/bin|/boot|/dev|/etc|/home|/lib|/lib32|/lib64|/media|/mnt|/opt|/proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/usr/local|/var)
            echo "Ошибка: недопустимый --prefix: $PREFIX" >&2
            exit 1
            ;;
    esac
    if [[ "$prefix_real" == "$root_real" || "$prefix_real" == "$root_real"/* || "$root_real" == "$prefix_real"/* ]]; then
        echo "Ошибка: --prefix не должен пересекаться с каталогом проекта." >&2
        exit 1
    fi
    if [[ -d "$prefix_real" && -n "$(ls -A -- "$prefix_real" 2>/dev/null)" && ! -f "$prefix_real/zapret.sh" ]]; then
        echo "Ошибка: $prefix_real не пуст и не похож на Zapret-Linux." >&2
        exit 1
    fi

    echo "[*] Копирую проект в $prefix_real ..."
    mkdir -p "$prefix_real"
    if ! tar -C "$ROOT" \
        --exclude='./.git' \
        --exclude='./.github' \
        --exclude='./.idea' \
        --exclude='./.vscode' \
        --exclude='./dist' \
        --exclude='./release' \
        --exclude='./conf.env' \
        --exclude='./test-results.txt' \
        --exclude='./lists/*.bak' \
        --exclude='./lists/list-general-user.txt' \
        --exclude='./lists/list-google-user.txt' \
        --exclude='./lists/list-discord-user.txt' \
        --exclude='./lists/services/*.disabled' \
        -cf - . | tar -C "$prefix_real" -xf -; then
        echo "Ошибка: не удалось скопировать проект в $prefix_real." >&2
        exit 1
    fi
    ROOT="$prefix_real"
    SELF="$prefix_real/zapret.sh"
fi

cd "$ROOT" || exit 1

echo "[*] Проверяю структуру проекта..."
[[ -f "$ROOT/zapret.sh" && ! -L "$ROOT/zapret.sh" ]] || { echo "Ошибка: zapret.sh отсутствует или является симлинком." >&2; exit 1; }
for d in bin lists strategies lib utils; do
    [[ -d "$ROOT/$d" && ! -L "$ROOT/$d" ]] || { echo "Ошибка: нет обычного каталога $d." >&2; exit 1; }
done
[[ ! -L "$ROOT/conf.env.example" ]] || { echo "Ошибка: conf.env.example не должен быть симлинком." >&2; exit 1; }

mkdir -p "$ROOT/lists/services"

find "$ROOT" -maxdepth 1 -type f -name '*.sh' -exec chmod 755 {} + 2>/dev/null || true
find "$ROOT/bin" -maxdepth 1 -type f -name 'nfqws*' -exec chmod 755 {} + 2>/dev/null || true
find "$ROOT/lists" -maxdepth 1 -type f -name '*.txt' -exec chmod 644 {} + 2>/dev/null || true
find "$ROOT/lists/services" -maxdepth 1 -type f -name '*.txt' -exec chmod 644 {} + 2>/dev/null || true

if [[ -L "$ROOT/conf.env" ]]; then
    echo "Ошибка: conf.env не должен быть симлинком." >&2
    exit 1
fi
if [[ ! -f "$ROOT/conf.env" ]]; then
    cp --remove-destination "$ROOT/conf.env.example" "$ROOT/conf.env" || {
        echo "Ошибка: не удалось создать conf.env из conf.env.example." >&2
        exit 1
    }
    echo "[+] Создан conf.env (strategy=general)"
fi
chmod 644 "$ROOT/conf.env" 2>/dev/null || true

if [[ ! -L "$ROOT/lists/ipset-all.txt" && ! -L "$ROOT/lists/ipset-all.txt.full" &&
      ! -s "$ROOT/lists/ipset-all.txt.full" && -s "$ROOT/lists/ipset-all.txt" ]]; then
    if grep -qvE '^[[:space:]]*(#|$)' "$ROOT/lists/ipset-all.txt" 2>/dev/null; then
        cp "$ROOT/lists/ipset-all.txt" "$ROOT/lists/ipset-all.txt.full"
        echo "[+] Создан lists/ipset-all.txt.full"
    fi
fi

for f in list-exclude-user.txt; do
    if [[ -L "$ROOT/lists/$f" ]]; then
        echo "Ошибка: $ROOT/lists/$f — символическая ссылка." >&2; exit 1
    fi
    [[ -f "$ROOT/lists/$f" ]] || cat > "$ROOT/lists/$f" <<'EOF'
EOF
done
if [[ -L "$ROOT/lists/ipset-exclude-user.txt" ]]; then
    echo "Ошибка: $ROOT/lists/ipset-exclude-user.txt — символическая ссылка." >&2; exit 1
fi
[[ -f "$ROOT/lists/ipset-exclude-user.txt" ]] || cat > "$ROOT/lists/ipset-exclude-user.txt" <<'EOF'
203.0.113.113/32
EOF
find "$ROOT/lists" -maxdepth 1 -type f -name '*.txt' -exec chmod 644 {} + 2>/dev/null || true

if [[ "$DO_DEPS" == "1" ]]; then
    "$ROOT/zapret.sh" install-deps || echo "[!] Установка зависимостей завершилась с ошибкой — проверьте вручную." >&2
else
    echo "[*] Установка зависимостей пропущена (--no-deps)"
fi

if [[ "$DO_SYMLINK" == "1" ]]; then
    mkdir -p /usr/local/bin
    ln -sf "$ROOT/zapret.sh" /usr/local/bin/zapret
    echo "[+] Симлинк: /usr/local/bin/zapret -> $ROOT/zapret.sh"
fi

"$ROOT/zapret.sh" services sync || echo "[!] Не удалось синхронизировать сервисные списки." >&2

if [[ -n "$STRATEGY" ]]; then
    "$ROOT/zapret.sh" set "$STRATEGY" || exit 1
fi

if [[ "$DO_PERMISSIONS" == "1" ]]; then
    "$ROOT/zapret.sh" permissions install || echo "[!] Не удалось настроить запуск без пароля." >&2
else
    echo "[*] Настройка запуска без пароля пропущена (--no-permissions)"
fi

if [[ "$DO_DESKTOP" == "1" ]]; then
    "$ROOT/zapret.sh" desktop install || echo "[!] Не удалось создать ярлык." >&2
else
    echo "[*] Создание ярлыка пропущено (--no-desktop)"
fi

if [[ "$DO_SERVICE" == "1" ]]; then
    if [[ "$DO_PERMISSIONS" == "1" && -x "/usr/local/sbin/zapret-linux" ]]; then
        /usr/local/sbin/zapret-linux service install || exit 1
    elif [[ "$DO_PERMISSIONS" == "1" ]]; then
        echo "[!] Запуск без пароля/root-owned копия не настроены — systemd-сервис пропущен." >&2
        echo "    Исправьте permissions install и повторите: sudo $ROOT/zapret.sh service install" >&2
    else
        "$ROOT/zapret.sh" service install || exit 1
    fi
fi

TARGET_USER="${SUDO_USER:-${DOAS_USER:-}}"
if [[ -n "$TARGET_USER" && "$TARGET_USER" != "root" ]]; then
    TARGET_GROUP="$(id -gn "$TARGET_USER" 2>/dev/null || echo "$TARGET_USER")"
    for d in lists utils; do
        [[ -e "$ROOT/$d" ]] && chown -R "$TARGET_USER:$TARGET_GROUP" "$ROOT/$d" 2>/dev/null || true
    done
    for f in conf.env; do
        [[ -e "$ROOT/$f" ]] && chown "$TARGET_USER:$TARGET_GROUP" "$ROOT/$f" 2>/dev/null || true
    done
fi

echo
echo "==============================================="
echo " Установка завершена"
echo "==============================================="
echo " Проект:   $ROOT"
echo " Меню:     $ROOT/zapret.sh menu"
echo " Тест:     sudo $ROOT/zapret.sh test all"
echo " Запуск:   sudo $ROOT/zapret.sh start general"
echo " Списки:   $ROOT/zapret.sh services"
if [[ "$DO_DESKTOP" == "1" ]]; then
    echo " Ярлык:    на рабочем столе и в меню приложений"
fi
if [[ "$DO_PERMISSIONS" == "1" ]]; then
    echo " Без sudo: настроено (проверка: $ROOT/zapret.sh permissions test)"
fi
if [[ "$DO_SERVICE" == "1" ]]; then
    echo " Сервис:   systemctl status zapret-linux"
else
    echo " Автозапуск: sudo $ROOT/zapret.sh service install"
fi
echo
echo " Не забудьте включить DoH/DoT в браузере или системе (см. README)."
echo "==============================================="
