#!/bin/bash
# One HTTP request on stdin, answered on stdout (run by socat per connection).
#   GET  /mode            -> "document" or "photo"
#   POST /mode  body=photo|document -> sets it, answers the new mode
# Made for Home Assistant's RESTful switch; see the README.
set -u
. /usr/local/lib/scansnap/mode-lib.sh

reply() {
    printf 'HTTP/1.1 %s\r\nContent-Type: text/plain\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' \
        "$1" "${#2}" "$2"
    exit 0
}

IFS=' ' read -r -t 5 METHOD TARGET _ || reply "400 Bad Request" "bad request"
TARGET="${TARGET%$'\r'}"
LEN=0
while IFS= read -r -t 5 LINE; do
    LINE="${LINE%$'\r'}"
    [ -z "$LINE" ] && break
    case "${LINE,,}" in
        content-length:*) LEN="${LINE#*:}"; LEN="${LEN//[!0-9]/}" ;;
    esac
done
LEN="${LEN:-0}"
[ "$LEN" -le 64 ] || reply "413 Payload Too Large" "too large"

BODY=""
[ "$LEN" -gt 0 ] && IFS= read -r -t 5 -N "$LEN" BODY
BODY=$(printf '%s' "$BODY" | tr -dc 'a-z')

case "$METHOD $TARGET" in
    "GET /mode")
        reply "200 OK" "$(get_mode)"
        ;;
    "POST /mode"|"PUT /mode")
        set_mode "$BODY" || reply "400 Bad Request" "mode must be document or photo"
        echo "Mode set to $BODY over HTTP" >&2
        reply "200 OK" "$BODY"
        ;;
    *)
        reply "404 Not Found" "not found"
        ;;
esac
