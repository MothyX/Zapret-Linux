#!/usr/bin/env bash

[[ -n "${_SERVICE_SH_LOADED:-}" ]] && return 0
_SERVICE_SH_LOADED=1

SERVICE_NAME="${SERVICE_NAME:-zapret-linux}"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"

_service_require_systemd() {
    have systemctl || die "systemd не найден. Используйте ручной запуск: ./zapret.sh start"
    [[ -d /run/systemd/system ]] || die "systemd не является активной системой инициализации."
}

service_status() {
    if ! have systemctl; then
        echo "systemd не найден."
        return 1
    fi
    if [[ ! -f "$SERVICE_FILE" ]]; then
        echo "Сервис $SERVICE_NAME не установлен."
        return 1
    fi
    systemctl status "$SERVICE_NAME" --no-pager 2>/dev/null || true
    return 0
}

service_install() {
    _service_require_systemd
    require_root

    if [[ ! -f "$SELF" ]]; then
        die "Не найден основной скрипт: $SELF"
    fi

    local exec_script="$SELF" exec_root="$ROOT"
    if [[ -x "$PRIV_CODE_ROOT/zapret.sh" ]]; then
        exec_script="$PRIV_CODE_ROOT/zapret.sh"
        exec_root="$PRIV_CODE_ROOT"
    else
        local owner bad
        owner="$(stat -c '%U' "$ROOT" 2>/dev/null || true)"
        bad="$(find "$ROOT" "$ROOT/zapret.sh" "$ROOT/launch.sh" "$ROOT/lib" "$ROOT/strategies" "$ROOT/bin" "$ROOT/VERSION" \
            \( ! -user root -o -perm /022 \) -print -quit 2>/dev/null || true)"
        if [[ "$owner" != "root" || -n "$bad" ]]; then
            die "Код проекта доступен на запись не-root: ${bad:-$ROOT}. Сначала: sudo ./zapret.sh permissions install"
        fi
    fi

    info "Создаю unit-файл $SERVICE_FILE..."
    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=Zapret-Linux — обход DPI для Discord/YouTube
Documentation="file://$exec_root/README.md"
After=network-online.target nss-lookup.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory="$exec_root"
Environment="ZAPRET_DATA_DIR=$DATA_ROOT"
Environment="ZAPRET_DATA_OWNER=${DATA_OWNER:-root}"
ExecStart=/usr/bin/env bash "$exec_script" run
ExecStopPost=-/usr/bin/env ZAPRET_STOP_FROM_SYSTEMD=1 bash "$exec_script" stop
Restart=on-failure
RestartSec=5
KillMode=mixed
TimeoutStopSec=15
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload || die "systemctl daemon-reload завершился ошибкой."
    systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || warn "Не удалось включить автозапуск."
    ok "Сервис установлен: $SERVICE_NAME"
    info "Запуск: systemctl start $SERVICE_NAME (или ./zapret.sh service start)"
}

service_remove() {
    _service_require_systemd
    require_root

    if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
        systemctl stop "$SERVICE_NAME" 2>/dev/null || true
    fi
    systemctl disable "$SERVICE_NAME" >/dev/null 2>&1 || true
    rm -f "$SERVICE_FILE"
    systemctl daemon-reload || true
    ok "Сервис $SERVICE_NAME удалён."
}

service_start() {
    _service_require_systemd
    require_root
    [[ -f "$SERVICE_FILE" ]] || die "Сервис не установлен. Сначала: ./zapret.sh service install"
    systemctl start "$SERVICE_NAME" || die "Не удалось запустить сервис."
    ok "Сервис запущен."
}

service_stop() {
    _service_require_systemd
    require_root
    systemctl stop "$SERVICE_NAME" 2>/dev/null || true
    ok "Сервис остановлен."
}

service_restart() {
    _service_require_systemd
    require_root
    [[ -f "$SERVICE_FILE" ]] || die "Сервис не установлен."
    systemctl restart "$SERVICE_NAME" || die "Не удалось перезапустить сервис."
    ok "Сервис перезапущен."
}

service_is_active() {
    have systemctl || return 1
    systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null
}
