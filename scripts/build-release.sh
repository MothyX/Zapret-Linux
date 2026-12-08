#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
VERSION="$(bash "$ROOT/scripts/version-info.sh" version)" || exit 1
CHANNEL="$(bash "$ROOT/scripts/version-info.sh" channel "$VERSION")"
PRERELEASE="$(bash "$ROOT/scripts/version-info.sh" prerelease "$VERSION")"
[[ -n "$VERSION" ]] || { echo "Ошибка: VERSION пуст." >&2; exit 1; }

NAME="zapret-linux-$VERSION"
OUT="${1:-${OUT_DIR:-$ROOT/dist}}"
case "$OUT" in
    /*) ;;
    *) OUT="$PWD/$OUT" ;;
esac
mkdir -p "$OUT"
OUT="$(cd -- "$OUT" && pwd -P)"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

rm -f "$OUT/$NAME.tar.gz" "$OUT/$NAME.zip" "$OUT/SHA256SUMS.txt"
echo "[i] Версия: $VERSION (канал: $CHANNEL, prerelease: $PRERELEASE)"

SRC="$STAGE/$NAME"
mkdir -p "$SRC"

tar -C "$ROOT" \
    --exclude='./.git' \
    --exclude='./.github' \
    --exclude='./.gitignore' \
    --exclude='./.gitattributes' \
    --exclude='./.idea' \
    --exclude='./.vscode' \
    --exclude='./dist' \
    --exclude='./release' \
    --exclude='./logs' \
    --exclude='./run' \
    --exclude='./conf.env' \
    --exclude='./test-results.txt' \
    --exclude='./lists/*.bak' \
    --exclude='./lists/list-general-user.txt' \
    --exclude='./lists/list-google-user.txt' \
    --exclude='./lists/list-discord-user.txt' \
    --exclude='./lists/services/*.disabled' \
    -cf - . | tar -C "$SRC" -xf -

find "$SRC" -maxdepth 1 -type f -name '*.sh' -exec chmod 755 {} + 2>/dev/null || true
find "$SRC/scripts" -maxdepth 1 -type f -name '*.sh' -exec chmod 755 {} + 2>/dev/null || true
find "$SRC/bin" -maxdepth 1 -type f -name 'nfqws*' -exec chmod 755 {} + 2>/dev/null || true
find "$SRC/lists" -maxdepth 1 -type f -name '*.txt' -exec chmod 644 {} + 2>/dev/null || true
find "$SRC/lists/services" -maxdepth 1 -type f -name '*.txt' -exec chmod 644 {} + 2>/dev/null || true

if [[ ! -x "$SRC/bin/nfqws" ]]; then
    echo "[x] exec-бит bin/nfqws не выставлен (Windows/MSYS)." >&2
    echo "    Соберите архив в GitHub Actions или на Linux." >&2
    echo "    Для локальной отладки: ALLOW_NONEXEC=1 bash scripts/build-release.sh" >&2
    [[ "${ALLOW_NONEXEC:-0}" == "1" ]] || exit 1
fi

TAR_MTIME=()
if [[ -n "${SOURCE_DATE_EPOCH:-}" ]]; then
    TAR_MTIME=(--mtime="@$SOURCE_DATE_EPOCH")
fi
tar -C "$STAGE" --owner=0 --group=0 --numeric-owner ${TAR_MTIME[@]+"${TAR_MTIME[@]}"} \
    -cf - "$NAME" | gzip -n > "$OUT/$NAME.tar.gz"

if command -v zip >/dev/null 2>&1; then
    (cd "$STAGE" && zip -Xqr "$OUT/$NAME.zip" "$NAME")
else
    echo "[!] zip не найден — .zip пропущен (на Linux: apt install zip)." >&2
fi

(
    cd "$OUT"
    sha256sum "$NAME.tar.gz" > SHA256SUMS.txt
    if [[ -f "$NAME.zip" ]]; then
        sha256sum "$NAME.zip" >> SHA256SUMS.txt
    fi
)

echo "[+] Готово: $OUT"
ls -lh "$OUT"
