#!/bin/bash
# Takes photos another scanner drops in a folder (for example a ScanSnap iX1600
# saving to a network share) and puts them in the PHOTO_DIR queue, from where
# immich-lib.sh hands them to Immich.
#
# A file is taken once its size and modification time have stayed the same for
# PHOTO_INBOX_SETTLE seconds, so one that is still arriving is left alone.

# Folder to watch; empty turns this off.
PHOTO_INBOX="${PHOTO_INBOX:-}"
PHOTO_INBOX_SETTLE="${PHOTO_INBOX_SETTLE:-15}"
# Seconds between looks at the folder.
PHOTO_INBOX_EVERY="${PHOTO_INBOX_EVERY:-5}"
LAST_INBOX_LOOK=0
INBOX_TAKEN=0
# Per file: "<size> <mtime> <when first seen like that>", or "ignored".
declare -A INBOX_SEEN=()

# Moves settled photos from PHOTO_INBOX to PHOTO_DIR; sets INBOX_TAKEN to how
# many. Call it directly, not in $(...): it remembers files between calls.
take_inbox() {
    INBOX_TAKEN=0
    [ -n "$PHOTO_INBOX" ] && [ -d "$PHOTO_INBOX" ] || return 0
    local now f base ext sig size mtime since ts name n tmp
    now=$(date +%s)
    [ $((now - LAST_INBOX_LOOK)) -ge "$PHOTO_INBOX_EVERY" ] || return 0
    LAST_INBOX_LOOK=$now

    # Forget files that have gone.
    for f in "${!INBOX_SEEN[@]}"; do
        [ -e "$f" ] || unset "INBOX_SEEN[$f]"
    done

    # The glob skips hidden files, such as macOS's ._ ones.
    for f in "$PHOTO_INBOX"/*; do
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        base=${f##*/}
        ext=${base##*.}
        case "${ext,,}" in
            jpg|jpeg) ext=jpg ;;
            tif|tiff) ext=tiff ;;
            *)
                if [ "${INBOX_SEEN[$f]:-}" != "ignored" ]; then
                    echo "Inbox: $base is not a JPEG or TIFF, left where it is"
                    INBOX_SEEN[$f]=ignored
                fi
                continue
                ;;
        esac

        sig=$(stat -c '%s %Y' "$f" 2>/dev/null) || continue
        read -r size mtime since <<<"${INBOX_SEEN[$f]:-}"
        if [ "$sig" != "$size $mtime" ]; then
            INBOX_SEEN[$f]="$sig $now"
            continue
        fi
        # An empty file is one the scanner has only just created.
        [ "$size" -gt 0 ] && [ $((now - since)) -ge "$PHOTO_INBOX_SETTLE" ] || continue

        # Numbered, not named after the original: a "-front" or "-back" in the
        # name would make immich-lib.sh stack it.
        ts=$(date -d "@$mtime" +%Y%m%d-%H%M%S)
        n=1
        while name=$(printf 'photo-%s-in%02d' "$ts" "$n") \
                && compgen -G "$PHOTO_DIR/$name.*" >/dev/null; do
            n=$((n + 1))
        done
        # Hidden name first, then rename: the queue never holds half a file,
        # even when the inbox is on another filesystem.
        tmp="$PHOTO_DIR/.$name.$ext.part"
        if mkdir -p "$PHOTO_DIR" && cp -p "$f" "$tmp" && mv -f "$tmp" "$PHOTO_DIR/$name.$ext"; then
            rm -f "$f"
            unset "INBOX_SEEN[$f]"
            INBOX_TAKEN=$((INBOX_TAKEN + 1))
            echo "Inbox: $base queued as $name.$ext"
        else
            rm -f "$tmp"
            echo "Inbox: couldn't queue $base, will retry"
        fi
    done
}
