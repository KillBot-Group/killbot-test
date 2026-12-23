#!/bin/bash
set -euo pipefail

DOMAIN="${1:-}"
KIND="${2:-access}"
MODE="${3:-cat}"
ROTATION="${4:-current}"

if [[ ! "$DOMAIN" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || [[ "$DOMAIN" == *..* ]]; then
    echo "Invalid domain" >&2
    exit 1
fi

case "$KIND" in
    access) FILE="/var/log/apache2/${DOMAIN}.access.log" ;;
    error) FILE="/var/log/apache2/${DOMAIN}.error.log" ;;
    verified.access) FILE="/var/log/apache2/${DOMAIN}.verified.access.log" ;;
    passed.access) FILE="/var/log/apache2/${DOMAIN}.passed.access.log" ;;
    *)
        echo "Invalid log type" >&2
        exit 1
        ;;
esac

case "$ROTATION" in
    current) ;;
    rotated) FILE="$FILE.1" ;;
    *) echo "Invalid log rotation" >&2; exit 1 ;;
esac
case "$MODE" in
    cat|check) ;;
    *) echo "Invalid log read mode" >&2; exit 1 ;;
esac

if [[ -L "$FILE" ]]; then
    echo "Log file is a symlink" >&2
    exit 1
fi
if [[ ! -f "$FILE" || ! -s "$FILE" ]]; then
    if [[ "$MODE" == check ]]; then
        printf '0\n'
    fi
    exit 0
fi

if [[ "$MODE" == check ]]; then
    stat -c '%s' -- "$FILE"
else
    cat -- "$FILE"
fi
