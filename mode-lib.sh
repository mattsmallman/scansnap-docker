#!/bin/bash
# Shared by scan-loop.sh and mode-api.sh: the scan mode lives in one file,
# "document" or "photo", read on every button press.

MODE_FILE="${MODE_FILE:-/config/mode}"
# Photo mode reverts to document mode after this many seconds, so a forgotten
# toggle doesn't send the next letter to the photo library. 0 turns it off.
PHOTO_MODE_RESET="${PHOTO_MODE_RESET:-7200}"

set_mode() {
    case "$1" in
        document|photo) ;;
        *) return 1 ;;
    esac
    mkdir -p "$(dirname "$MODE_FILE")"
    local tmp="$MODE_FILE.tmp.$$"
    echo "$1" > "$tmp" && mv -f "$tmp" "$MODE_FILE"
}

get_mode() {
    local mode=""
    [ -f "$MODE_FILE" ] && mode=$(tr -dc 'a-z' < "$MODE_FILE")
    case "$mode" in
        photo)
            if [ "$PHOTO_MODE_RESET" -gt 0 ]; then
                local age=$(( $(date +%s) - $(stat -c %Y "$MODE_FILE") ))
                if [ "$age" -ge "$PHOTO_MODE_RESET" ]; then
                    set_mode document
                    echo document
                    return
                fi
            fi
            echo photo
            ;;
        document) echo document ;;
        *)
            set_mode document
            echo document
            ;;
    esac
}
