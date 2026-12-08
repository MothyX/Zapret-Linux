#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
FIELD="${1:-version}"
INPUT="${2:-}"

if [[ -n "$INPUT" ]]; then
    VERSION="$INPUT"
else
    VERSION="$(head -n1 "$ROOT/VERSION" | tr -d '\r[:space:]')"
fi

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z]+([.-][0-9A-Za-z]+)*)?$ ]]; then
    echo "Некорректная версия: '$VERSION' (ожидается 1.0.0, 1.0.0.beta, 1.0.0-alpha.1 и т.п.)" >&2
    exit 1
fi

BASE="$VERSION"
PRE=""
if [[ "$VERSION" =~ ^([0-9]+\.[0-9]+\.[0-9]+)([.-](.+))?$ ]]; then
    BASE="${BASH_REMATCH[1]}"
    PRE="${BASH_REMATCH[3]:-}"
fi

PRERELEASE="false"
CHANNEL="stable"
if [[ -n "$PRE" ]]; then
    PRERELEASE="true"
    case "${PRE,,}" in
        alpha*|a[0-9]*) CHANNEL="alpha" ;;
        beta*|b[0-9]*)  CHANNEL="beta" ;;
        rc*|rc[0-9]*)   CHANNEL="rc" ;;
        test*|t[0-9]*)  CHANNEL="test" ;;
        dev*)           CHANNEL="dev" ;;
        *)              CHANNEL="prerelease" ;;
    esac
fi

TAG="v$VERSION"
TAG_ALT="$TAG"
if [[ -n "$PRE" ]]; then
    TAG_ALT="v$BASE-$PRE"
fi

case "$FIELD" in
    version)    printf '%s\n' "$VERSION" ;;
    base)       printf '%s\n' "$BASE" ;;
    prerelease) printf '%s\n' "$PRERELEASE" ;;
    channel)    printf '%s\n' "$CHANNEL" ;;
    tag)        printf '%s\n' "$TAG" ;;
    tag-alt)    printf '%s\n' "$TAG_ALT" ;;
    title)      printf 'Zapret-Linux %s\n' "$VERSION" ;;
    json)
        printf '{"version":"%s","base":"%s","prerelease":%s,"channel":"%s","tag":"%s","tag_alt":"%s"}\n' \
            "$VERSION" "$BASE" "$PRERELEASE" "$CHANNEL" "$TAG" "$TAG_ALT"
        ;;
    *)
        echo "Неизвестное поле: $FIELD" >&2
        echo "Допустимо: version, base, prerelease, channel, tag, tag-alt, title, json" >&2
        exit 1
        ;;
esac
