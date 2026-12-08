#!/usr/bin/env bash

SELF="$(readlink -f -- "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
ROOT="$(cd -- "$(dirname -- "$SELF")" && pwd -P)"
TARGET="$ROOT/zapret.sh"

if [[ ! -x "$TARGET" ]]; then
    echo "Не найден исполняемый файл: $TARGET" >&2
    read -r -p "Нажмите Enter для выхода..." _ || true
    exit 1
fi

exec "$TARGET" menu
