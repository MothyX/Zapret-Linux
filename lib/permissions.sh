#!/usr/bin/env bash

[[ -n "${_PERMISSIONS_SH_LOADED:-}" ]] && return 0
_PERMISSIONS_SH_LOADED=1

SUDOERS_FILE="${SUDOERS_FILE:-/etc/sudoers.d/zapret-linux}"
DOAS_CONF="${DOAS_CONF:-/etc/doas.conf}"
PRIV_WRAPPER="${PRIV_WRAPPER:-/usr/local/sbin/zapret-linux}"
PRIV_CODE_ROOT="${PRIV_CODE_ROOT:-/usr/local/lib/zapret-linux}"
DOAS_BEGIN="# >>> zapret-linux >>>"
DOAS_END="# <<< zapret-linux <<<"

_permissions_target_user() {
    local candidate="${SUDO_USER:-${DOAS_USER:-}}"
    if [[ -n "$candidate" && "$candidate" != "root" ]]; then
        printf '%s\n' "$candidate"
        return 0
    fi
    if is_root; then
        printf 'root\n'
    else
        id -un
    fi
}

_permissions_copy_regular_files() {
    local src="$1" dst="$2"
    local f rel
    [[ -d "$src" ]] || return 0
    while IFS= read -r -d '' f; do
        rel="${f#"$src"/}"
        install -D -o root -g root -m 644 "$f" "$dst/$rel" || return 1
    done < <(find "$src" -type f ! -type l -print0 2>/dev/null)
    return 0
}

_permissions_build_code_copy() {
    local src="$1" tmp="$PRIV_CODE_ROOT.new.$$"
    local f

    [[ -d "$src" ]] || { err "Исходный каталог не найден: $src"; return 1; }
    [[ -f "$src/zapret.sh" ]] || { err "Не найден $src/zapret.sh"; return 1; }
    [[ ! -L "$src/zapret.sh" ]] || { err "$src/zapret.sh не должен быть симлинком."; return 1; }
    [[ -d "$src/lib" && -d "$src/strategies" ]] || { err "В $src нет lib/ или strategies/"; return 1; }
    if [[ "$(readlink -f "$src")" == "$(readlink -f "$PRIV_CODE_ROOT" 2>/dev/null || true)" ]]; then
        err "Исходный каталог совпадает с root-копией кода."
        return 1
    fi

    rm -rf -- "$tmp"
    mkdir -p "$tmp" || return 1
    chmod 755 "$tmp"

    info "Копирую код в $PRIV_CODE_ROOT ..."
    for f in zapret.sh launch.sh VERSION LICENSE.txt NOTICE README.md; do
        [[ -f "$src/$f" && ! -L "$src/$f" ]] || continue
        install -o root -g root -m 644 "$src/$f" "$tmp/$f" || { rm -rf "$tmp"; return 1; }
    done

    local d
    for d in lib strategies bin; do
        if [[ ! -d "$src/$d" || -L "$src/$d" ]]; then
            err "Не найден обычный каталог $src/$d (симлинки запрещены)."
            rm -rf "$tmp"
            return 1
        fi
        mkdir -p "$tmp/$d" || { rm -rf "$tmp"; return 1; }
        _permissions_copy_regular_files "$src/$d" "$tmp/$d" || { rm -rf "$tmp"; return 1; }
    done

    find "$tmp" -type d -exec chmod 755 {} + 2>/dev/null || true
    find "$tmp" -type f \( -name '*.sh' -o -path "$tmp/bin/nfqws*" \) -exec chmod 755 {} + 2>/dev/null || true
    find "$tmp" -type f ! -path "$tmp/bin/nfqws*" ! -name '*.sh' -exec chmod 644 {} + 2>/dev/null || true
    chown -R root:root "$tmp" 2>/dev/null || true
    chmod -R go-w "$tmp" 2>/dev/null || true
    if find "$tmp" \( ! -user root -o -perm /022 \) -print -quit 2>/dev/null | grep -q .; then
        err "Root-копия содержит файлы не от root или доступные на запись — копия не создана."
        rm -rf "$tmp"
        return 1
    fi

    while IFS= read -r -d '' f; do
        if ! bash -n "$f" >/dev/null 2>&1; then
            err "Синтаксическая ошибка в $f — root-копия не создана."
            rm -rf "$tmp"
            return 1
        fi
    done < <(find "$tmp" -name '*.sh' -type f -print0)

    local old="$PRIV_CODE_ROOT.old.$$"
    if [[ -e "$PRIV_CODE_ROOT" ]]; then
        rm -rf -- "$old"
        mv "$PRIV_CODE_ROOT" "$old" || { rm -rf "$tmp"; return 1; }
    fi
    if ! mv "$tmp" "$PRIV_CODE_ROOT"; then
        [[ -e "$old" ]] && mv "$old" "$PRIV_CODE_ROOT" 2>/dev/null || true
        rm -rf "$tmp"
        return 1
    fi
    rm -rf -- "$old"
    chmod 755 "$PRIV_CODE_ROOT"
    return 0
}

_permissions_write_wrapper() {
    local user="$1" data="$2"
    local tmp
    tmp="$(mktemp)" || return 1
    cat > "$tmp" <<EOF
#!/usr/bin/env bash
export ZAPRET_DATA_DIR=$(printf '%q' "$data")
export ZAPRET_DATA_OWNER=$(printf '%q' "$user")
export ZAPRET_RUNNING_VIA_WRAPPER=1

cmd="\${1:-}"
sub="\${2:-}"

case "\$cmd" in
    start|stop|kill|restart|run|test|set|strategy|game-filter|gamefilter|ipset|hosts|service|permissions|diagnostics|diag|version|--version|-v)
        ;;
    *)
        echo "zapret-linux: команда '\$cmd' недоступна без пароля." >&2
        echo "Откройте меню: $(printf '%q' "$data/launch.sh")" >&2
        exit 126
        ;;
esac

case "\$cmd" in
    permissions)
        case "\$sub" in
            install|setup|update)
                echo "zapret-linux: permissions install требует явный sudo с паролем." >&2
                exit 126
                ;;
            status|show|test|check|remove|uninstall|"")
                ;;
            *)
                echo "zapret-linux: неизвестная команда permissions '\$sub'." >&2
                exit 126
                ;;
        esac
        ;;
    service)
        case "\$sub" in
            status|install|remove|start|stop|restart|"")
                ;;
            *)
                echo "zapret-linux: неизвестная команда service '\$sub'." >&2
                exit 126
                ;;
        esac
        ;;
    ipset)
        case "\$sub" in
            status|loaded|none|any|"")
                ;;
            *)
                echo "zapret-linux: команда ipset '\$sub' недоступна без пароля." >&2
                exit 126
                ;;
        esac
        ;;
    hosts)
        case "\$sub" in
            show|"")
                ;;
            *)
                echo "zapret-linux: hosts '\$sub' требует явный sudo с паролем." >&2
                exit 126
                ;;
        esac
        ;;
esac

unset BASH_ENV ENV CDPATH LD_PRELOAD LD_LIBRARY_PATH
exec /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root \
    ZAPRET_DATA_DIR="\$ZAPRET_DATA_DIR" \
    ZAPRET_DATA_OWNER="\$ZAPRET_DATA_OWNER" \
    ZAPRET_RUNNING_VIA_WRAPPER=1 \
    bash $(printf '%q' "$PRIV_CODE_ROOT/zapret.sh") "\$@"
EOF
    install -o root -g root -m 755 "$tmp" "$PRIV_WRAPPER" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    return 0
}

_permissions_write_sudoers() {
    local user="$1"
    local tmp
    tmp="$(mktemp)" || return 1
    cat > "$tmp" <<EOF
$user ALL=(root) NOPASSWD: $PRIV_WRAPPER
EOF

    if have visudo; then
        if ! visudo -cf "$tmp" >/dev/null 2>&1; then
            rm -f "$tmp"
            err "visudo отклонил правило sudoers — изменения не применены."
            return 1
        fi
    fi

    install -o root -g root -m 440 "$tmp" "$SUDOERS_FILE" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    return 0
}

_doas_remove_block() {
    [[ -f "$DOAS_CONF" && ! -L "$DOAS_CONF" ]] || return 0
    if grep -qF "$DOAS_BEGIN" "$DOAS_CONF" 2>/dev/null && \
       ! grep -qF "$DOAS_END" "$DOAS_CONF" 2>/dev/null; then
        err "В $DOAS_CONF найден BEGIN без END — исправьте файл вручную."
        return 1
    fi
    local tmp
    tmp="$(mktemp)" || return 1
    awk -v b="$DOAS_BEGIN" -v e="$DOAS_END" '
        $0==b {skip=1; next}
        $0==e {skip=0; next}
        !skip {print}
    ' "$DOAS_CONF" > "$tmp" || { rm -f "$tmp"; return 1; }
    cp -f "$DOAS_CONF" "$DOAS_CONF.zapret.bak" 2>/dev/null || true
    cat "$tmp" > "$DOAS_CONF" || { rm -f "$tmp"; return 1; }
    rm -f "$tmp"
    return 0
}

_permissions_write_doas() {
    local user="$1"
    [[ -L "$DOAS_CONF" ]] && { err "Отказ: $DOAS_CONF — символическая ссылка."; return 1; }
    _doas_remove_block || return 1
    {
        echo "$DOAS_BEGIN"
        echo "# Zapret-Linux — запуск без пароля (создано $(date '+%Y-%m-%d %H:%M:%S'))"
        echo "permit nopass $user as root cmd $PRIV_WRAPPER"
        echo "$DOAS_END"
    } >> "$DOAS_CONF" || return 1
    chmod 600 "$DOAS_CONF" 2>/dev/null || true
    return 0
}

permissions_install() {
    if [[ "${ZAPRET_RUNNING_VIA_WRAPPER:-0}" == "1" ]]; then
        err "permissions install нельзя запускать через passwordless-обёртку. Используйте: sudo ./zapret.sh permissions install"
        return 1
    fi
    require_root

    local user owner
    user="${1:-$(_permissions_target_user)}"
    if [[ ! "$user" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || ! id -u -- "$user" >/dev/null 2>&1; then
        err "Некорректный пользователь: $user"
        return 1
    fi
    owner="$(stat -c '%U' "$DATA_ROOT" 2>/dev/null || echo unknown)"
    if [[ "$user" == "root" ]]; then
        warn "Не удалось определить обычного пользователя (SUDO_USER/DOAS_USER не задан)."
        warn "Укажите явно: sudo ./zapret.sh permissions install <user>"
    fi

    _permissions_build_code_copy "$DATA_ROOT" || { err "Не удалось создать root-owned копию кода."; return 1; }

    info "Создаю обёртку: $PRIV_WRAPPER"
    _permissions_write_wrapper "$user" "$DATA_ROOT" || { err "Не удалось создать $PRIV_WRAPPER"; return 1; }

    local configured=0
    if have sudo; then
        info "Настраиваю sudoers: $SUDOERS_FILE"
        if ! _permissions_write_sudoers "$user"; then
            err "Не удалось настроить sudoers."
            return 1
        fi
        configured=1
    fi
    if have doas; then
        info "Настраиваю doas: $DOAS_CONF"
        if ! _permissions_write_doas "$user"; then
            warn "Не удалось настроить doas."
        else
            configured=1
        fi
    fi

    if [[ "$configured" -eq 0 ]]; then
        rm -f "$PRIV_WRAPPER"
        err "Не найдены sudo или doas. Установите sudo и повторите."
        return 1
    fi

    ok "Безопасный запуск без пароля настроен для пользователя: $user"
    echo "  root-owned код: $PRIV_CODE_ROOT"
    echo "  данные:         $DATA_ROOT"
    echo
    if [[ "$owner" != "root" ]]; then
        info "Данные принадлежат '$owner' — это нормально: conf.env и lists/ остаются редактируемыми."
    fi
    info "После изменения кода повторите: sudo ./zapret.sh permissions install"
    info "Проверка: $(basename "$SELF") permissions status"
}

permissions_remove() {
    require_root

    if [[ -f "$SUDOERS_FILE" ]]; then
        rm -f "$SUDOERS_FILE"
        ok "Удалён $SUDOERS_FILE"
    else
        info "Файл sudoers не найден."
    fi

    if [[ -f "$DOAS_CONF" ]] && grep -Fq "$DOAS_BEGIN" "$DOAS_CONF" 2>/dev/null; then
        _doas_remove_block && ok "Удалён блок zapret-linux из $DOAS_CONF"
    fi

    if [[ -e "$PRIV_WRAPPER" ]]; then
        rm -f "$PRIV_WRAPPER"
        ok "Удалена обёртка $PRIV_WRAPPER"
    else
        info "Обёртка не найдена."
    fi

    case "$PRIV_CODE_ROOT" in
        /usr/local/lib/zapret-linux|/opt/zapret-linux)
            if [[ -d "$PRIV_CODE_ROOT" ]]; then
                rm -rf -- "$PRIV_CODE_ROOT"
                ok "Удалена root-копия кода $PRIV_CODE_ROOT"
            fi
            ;;
        *)
            warn "Не удаляю нестандартный путь root-копии: $PRIV_CODE_ROOT"
            ;;
    esac
}

permissions_test() {
    if is_root; then
        info "Вы уже root — NOPASSWD-проверка не требуется."
        return 0
    fi
    if have sudo && sudo -n "$PRIV_WRAPPER" version >/dev/null 2>&1; then
        ok "sudo без пароля работает: $PRIV_WRAPPER"
        return 0
    fi
    if have doas && doas -n "$PRIV_WRAPPER" version >/dev/null 2>&1; then
        ok "doas без пароля работает: $PRIV_WRAPPER"
        return 0
    fi
    err "Запуск без пароля не работает."
    info "Выполните: sudo $(basename "$SELF") permissions install"
    return 1
}

permissions_status() {
    local user
    user="$(_permissions_target_user)"

    echo "Пользователь: $user"
    echo "Данные:       $DATA_ROOT"
    echo "Root-код:     $PRIV_CODE_ROOT"
    if [[ -d "$PRIV_CODE_ROOT" ]]; then
        local code_owner code_mode
        code_owner="$(stat -c '%U:%G' "$PRIV_CODE_ROOT" 2>/dev/null || echo unknown)"
        code_mode="$(stat -c '%a' "$PRIV_CODE_ROOT" 2>/dev/null || echo '?')"
        echo "  владелец:   $code_owner, права: $code_mode"
        if [[ "$code_owner" != "root:root" ]]; then
            warn "Root-код принадлежит не root — это небезопасно."
        fi
        if find "$PRIV_CODE_ROOT" -xdev \( ! -user root -o -perm /022 \) -print -quit 2>/dev/null | grep -q .; then
            warn "В root-коде есть файлы не от root или доступные на запись."
        else
            echo "  запись:     только root (OK)"
        fi
    else
        echo "  статус:     не создан"
    fi

    echo
    echo "Обёртка:      $PRIV_WRAPPER"
    if [[ -x "$PRIV_WRAPPER" ]]; then
        echo "  статус:     существует"
        sed 's/^/  /' "$PRIV_WRAPPER" 2>/dev/null | head -n 7
    else
        echo "  статус:     не создана"
    fi

    echo
    echo "sudoers:      $SUDOERS_FILE"
    if [[ -f "$SUDOERS_FILE" ]]; then
        sed 's/^/  /' "$SUDOERS_FILE" 2>/dev/null || echo "  (нет доступа на чтение — запустите с sudo)"
    else
        echo "  не настроен"
    fi

    echo
    echo "doas:         $DOAS_CONF"
    if [[ -f "$DOAS_CONF" ]] && grep -Fq "$DOAS_BEGIN" "$DOAS_CONF" 2>/dev/null; then
        awk -v b="$DOAS_BEGIN" -v e="$DOAS_END" '$0==b{show=1} show{print} $0==e{show=0}' "$DOAS_CONF" | sed 's/^/  /'
    else
        echo "  блок zapret-linux не найден"
    fi

    echo
    if is_root; then
        info "Проверка NOPASSWD доступна обычному пользователю: $(basename "$SELF") permissions test"
    else
        permissions_test || true
    fi
}

permissions_command() {
    local sub="${1:-status}"
    shift || true
    case "$sub" in
        install|setup|update)
            permissions_install "${1:-}"
            ;;
        remove|uninstall)
            permissions_remove
            ;;
        status|show)
            permissions_status
            ;;
        test|check)
            permissions_test
            ;;
        -h|--help|help)
            cat <<EOF
Использование: $(basename "$0") permissions <команда>

Команды:
  install [user]  Создать root-owned копию кода и NOPASSWD для обёртки
  update          Обновить root-owned копию кода
  status          Показать настройки и проверку прав
  test            Проверить запуск без пароля
  remove          Удалить настройки и root-копию

Алиас: setup-permissions
EOF
            ;;
        *)
            err "Неизвестная команда permissions: $sub (см. permissions --help)"
            return 1
            ;;
    esac
}
