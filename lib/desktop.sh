#!/usr/bin/env bash

[[ -n "${_DESKTOP_SH_LOADED:-}" ]] && return 0
_DESKTOP_SH_LOADED=1

_desktop_target_user() {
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

_desktop_target_home() {
    local user="$1" home=""
    if have getent; then
        home="$(getent passwd "$user" 2>/dev/null | cut -d: -f6)"
    fi
    if [[ -z "$home" ]]; then
        home="$(awk -F: -v u="$user" '$1 == u { print $6; exit }' /etc/passwd 2>/dev/null || true)"
    fi
    [[ -n "$home" ]] || home="$HOME"
    printf '%s\n' "$home"
}

_desktop_target_group() {
    local user="$1"
    id -gn "$user" 2>/dev/null || id -gn
}

_desktop_as_user() {
    local user="$1"
    shift
    if is_root && [[ "$user" != "root" ]]; then
        if have sudo; then
            sudo -u "$user" -- "$@"
        elif have runuser; then
            runuser -u "$user" -- "$@"
        else
            "$@"
        fi
    else
        "$@"
    fi
}

_desktop_dir_for_user() {
    local user="$1" home="$2" d="" home_real d_real
    if have xdg-user-dir; then
        d="$(_desktop_as_user "$user" xdg-user-dir DESKTOP 2>/dev/null || true)"
    fi
    if [[ -z "$d" || "$d" == "$home" ]]; then
        d="$home/Desktop"
    fi
    home_real="$(readlink -m -- "$home" 2>/dev/null || true)"
    d_real="$(readlink -m -- "$d" 2>/dev/null || true)"
    if [[ -z "$home_real" || -z "$d_real" || "$d_real" != "$home_real"/* ]]; then
        d="$home/Desktop"
    fi
    printf '%s\n' "$d"
}

_desktop_write_file() {
    local path="$1" user="$2" group="$3"
    local exec_cmd="$ROOT/launch.sh"
    [[ "$exec_cmd" == *" "* ]] && exec_cmd="\"$exec_cmd\""

    local dir tmp
    dir="$(dirname -- "$path")"
    if is_root && [[ "$user" != "root" ]]; then
        _desktop_as_user "$user" mkdir -p "$dir" || return 1
        mkdir -p "$RUN_DIR" 2>/dev/null || true
        tmp="$(mktemp "$RUN_DIR/desktop.XXXXXX" 2>/dev/null)" || return 1
    else
        mkdir -p "$dir" || return 1
        tmp="$(mktemp "$dir/.zapret-desktop.XXXXXX" 2>/dev/null)" || return 1
    fi

    cat > "$tmp" <<EOF
[Desktop Entry]
Version=1.0
Type=Application
Name=Zapret Linux
Comment=Обход DPI для Discord и YouTube (nfqws + nftables)
Exec=$exec_cmd
Path=$ROOT
Icon=network-workgroup
Terminal=true
Categories=Network;System;
Keywords=zapret;discord;youtube;dpi;vpn;nfqws;
StartupNotify=true
EOF

    chmod 755 "$tmp" 2>/dev/null || true
    if is_root && [[ "$user" != "root" ]]; then
        cp --remove-destination "$tmp" "$path" || { rm -f "$tmp"; return 1; }
        rm -f "$tmp"
        chown "$user:$group" "$path" 2>/dev/null || true
    else
        mv -f "$tmp" "$path" || { rm -f "$tmp"; return 1; }
    fi
    return 0
}

desktop_install() {
    local user home group desktop_dir apps_dir desktop_file apps_file
    user="$(_desktop_target_user)"
    home="$(_desktop_target_home "$user")"
    group="$(_desktop_target_group "$user")"
    desktop_dir="$(_desktop_dir_for_user "$user" "$home")"
    apps_dir="$home/.local/share/applications"
    desktop_file="$desktop_dir/zapret-linux.desktop"
    apps_file="$apps_dir/zapret-linux.desktop"

    if [[ ! -x "$ROOT/launch.sh" ]]; then
        chmod +x "$ROOT/launch.sh" 2>/dev/null || true
    fi
    if [[ ! -x "$ROOT/launch.sh" ]]; then
        err "Не найден исполняемый $ROOT/launch.sh"
        return 1
    fi

    info "Создаю ярлык на рабочем столе: $desktop_file"
    _desktop_write_file "$desktop_file" "$user" "$group" || { err "Не удалось создать ярлык на рабочем столе."; return 1; }

    info "Создаю ярлык в меню приложений: $apps_file"
    _desktop_write_file "$apps_file" "$user" "$group" || { err "Не удалось создать ярлык в меню."; return 1; }

    if have gio; then
        _desktop_as_user "$user" gio set "$desktop_file" metadata::trusted true >/dev/null 2>&1 || true
    fi

    if have update-desktop-database; then
        _desktop_as_user "$user" update-desktop-database "$apps_dir" >/dev/null 2>&1 || true
    fi

    ok "Ярлык установлен для пользователя: $user"
    echo "  Рабочий стол: $desktop_file"
    echo "  Меню:        $apps_file"
    if ! is_root; then
        info "Если ярлык на рабочем столе не запускается, включите «Разрешить запуск» в свойствах файла."
    fi
}

desktop_remove() {
    local user home desktop_dir apps_dir
    user="$(_desktop_target_user)"
    home="$(_desktop_target_home "$user")"
    desktop_dir="$(_desktop_dir_for_user "$user" "$home")"
    apps_dir="$home/.local/share/applications"

    local removed=0 f
    for f in "$desktop_dir/zapret-linux.desktop" "$apps_dir/zapret-linux.desktop"; do
        if [[ -e "$f" ]]; then
            rm -f "$f"
            ok "Удалён: $f"
            ((removed++))
        fi
    done
    if [[ "$removed" -eq 0 ]]; then
        info "Ярлыки не найдены."
    fi
    if have update-desktop-database && [[ -d "$apps_dir" ]]; then
        _desktop_as_user "$user" update-desktop-database "$apps_dir" >/dev/null 2>&1 || true
    fi
}

desktop_status() {
    local user home desktop_dir apps_dir
    user="$(_desktop_target_user)"
    home="$(_desktop_target_home "$user")"
    desktop_dir="$(_desktop_dir_for_user "$user" "$home")"
    apps_dir="$home/.local/share/applications"

    echo "Пользователь: $user"
    local f
    for f in "$desktop_dir/zapret-linux.desktop" "$apps_dir/zapret-linux.desktop"; do
        if [[ -f "$f" ]]; then
            echo "  [+] $f"
        else
            echo "  [-] $f"
        fi
    done
}

desktop_command() {
    local sub="${1:-install}"
    shift || true
    case "$sub" in
        install|create|add)
            desktop_install
            ;;
        remove|uninstall|delete)
            desktop_remove
            ;;
        status|show)
            desktop_status
            ;;
        -h|--help|help)
            cat <<EOF
Использование: $(basename "$0") desktop <команда>

Команды:
  install   Создать ярлык на рабочем столе и в меню приложений
  remove    Удалить ярлыки
  status    Показать пути ярлыков

Для запуска без пароля сначала выполните:
  sudo $(basename "$0") permissions install
EOF
            ;;
        *)
            err "Неизвестная команда desktop: $sub (см. desktop --help)"
            return 1
            ;;
    esac
}
