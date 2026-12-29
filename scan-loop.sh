#!/bin/bash
set -uo pipefail

OUTPUT_DIR="${OUTPUT_DIR:-/output}"
RESOLUTION="${RESOLUTION:-300}"
MODE="${MODE:-Color}"
SOURCE="${SOURCE:-ADF Duplex}"
POLL_INTERVAL="${POLL_INTERVAL:-0.5}"
DEBOUNCE="${DEBOUNCE:-3}"
# Optional Healthchecks-style ping URL (no trailing slash). Pinged hourly while
# the loop runs, with the scanner attached or in standby, and at /fail when a
# scan fails.
HC_URL="${HC_URL:-}"
HC_EVERY="${HC_EVERY:-3600}"
# Seconds the scanner may stop answering before the loop treats it as gone
# (standby with the flaps closed, or unplugged) and waits for it again.
LOST_AFTER="${LOST_AFTER:-60}"
# Touched on every pass of the loop; the Docker healthcheck reads its age.
ALIVE_FILE=/tmp/scanner-ok

# Photo mode: chosen per button press from the mode file (see mode-lib.sh).
PHOTO_DIR="${PHOTO_DIR:-/photos}"
PHOTO_RESOLUTION="${PHOTO_RESOLUTION:-600}"
PHOTO_SOURCE="${PHOTO_SOURCE:-ADF Duplex}"
PHOTO_FORMAT="${PHOTO_FORMAT:-jpg}"
PHOTO_QUALITY="${PHOTO_QUALITY:-95}"
PHOTO_TIMEOUT="${PHOTO_TIMEOUT:-600}"
# Trim scanner background from the sides of photos (photocrop.sh). 0 = off.
PHOTO_CROP="${PHOTO_CROP:-1}"
DOC_TIMEOUT="${DOC_TIMEOUT:-120}"
# Safety net in document mode: a page whose paper area is at least this
# percent mid-tones looks like a photo. Its untouched scan is kept in
# PHOTO_DIR/review and HA_WEBHOOK_URL (if set) is told. 0 turns it off.
PHOTO_DETECT="${PHOTO_DETECT:-30}"
HA_WEBHOOK_URL="${HA_WEBHOOK_URL:-}"
# Port for the mode API inside the container; 0 turns it off.
MODE_API_PORT="${MODE_API_PORT:-8099}"

. /usr/local/lib/scansnap/mode-lib.sh
. /usr/local/lib/scansnap/immich-lib.sh
. /usr/local/lib/scansnap/inbox-lib.sh
. /usr/local/lib/scansnap/photocrop.sh

hc() {
    [ -n "$HC_URL" ] || return 0
    curl -fsS -m 10 --retry 3 -o /dev/null --data-raw "${2:-}" "$HC_URL$1" || echo "heartbeat ping failed"
}

echo "ScanSnap button scanner starting..."
echo "Documents: $OUTPUT_DIR | Resolution: $RESOLUTION | Mode: $MODE | Source: $SOURCE"
echo "Photos: $PHOTO_DIR | Resolution: $PHOTO_RESOLUTION | Source: $PHOTO_SOURCE | Format: $PHOTO_FORMAT"
echo "Scan mode now: $(get_mode) (file $MODE_FILE)"
if immich_enabled; then
    echo "Photos go to Immich at $IMMICH_URL; files wait in $PHOTO_DIR until it has them"
else
    echo "Immich not configured: photos stay in $PHOTO_DIR"
fi
if [ -n "$PHOTO_INBOX" ]; then
    echo "Photos dropped in $PHOTO_INBOX are taken too"
    [ -d "$PHOTO_INBOX" ] || echo "WARNING: $PHOTO_INBOX does not exist"
fi

if [ "$MODE_API_PORT" != "0" ]; then
    # Restart socat if it ever exits; one mode-api.sh per connection.
    ( while true; do
        socat TCP-LISTEN:"$MODE_API_PORT",reuseaddr,fork EXEC:/usr/local/bin/mode-api.sh
        echo "mode API exited, restarting"
        sleep 2
    done ) &
    echo "Mode API listening on port $MODE_API_PORT"
fi

# Run a command that may outlast the healthcheck window, keeping it fed.
keep_alive() {
    ( while sleep 20; do touch "$ALIVE_FILE"; done ) &
    local feeder=$!
    "$@"
    kill "$feeder" 2>/dev/null
    wait "$feeder" 2>/dev/null
}

LAST_PING=0
# Hourly heartbeat: the loop is alive, whatever the scanner is doing.
alive() {
    touch "$ALIVE_FILE"
    local now
    now=$(date +%s)
    # Photos from another scanner: queue them, and upload them straight away.
    take_inbox
    if [ "$INBOX_TAKEN" -gt 0 ] && immich_enabled; then
        keep_alive upload_pending >/dev/null
        if ls "$PHOTO_DIR"/photo-* >/dev/null 2>&1; then
            echo "Photos waiting for Immich, retrying every ${IMMICH_RETRY}s"
            hc "/fail" "photos from the inbox could not be uploaded to Immich"
        fi
    fi
    # Retry photos Immich didn't take earlier.
    if immich_enabled && [ $((now - LAST_UPLOAD_TRY)) -ge "$IMMICH_RETRY" ] \
            && ls "$PHOTO_DIR"/photo-* >/dev/null 2>&1; then
        keep_alive upload_pending >/dev/null
    fi
    if [ $((now - LAST_PING)) -ge "$HC_EVERY" ]; then
        hc "" "$1"
        LAST_PING=$now
    fi
}

# Report what the scanner's sensors say after a scan, and a timeout or error.
check_scan() {
    local exit_code=$1 timeout_s=$2
    SENSORS=$(scanimage -d "$DEVICE" -A 2>/dev/null | grep -E '\[hardware\]' || true)
    if echo "$SENSORS" | grep -q 'cover-open.*\[yes\]'; then
        echo "[$TIMESTAMP] SENSOR: Cover open detected"
    fi
    if echo "$SENSORS" | grep -q 'omr-df.*\[yes\]'; then
        echo "[$TIMESTAMP] SENSOR: Double feed detected"
    fi
    if echo "$SENSORS" | grep -q 'double-feed.*\[yes\]'; then
        echo "[$TIMESTAMP] SENSOR: Double feed confirmed"
    fi
    ERROR_CODE=$(echo "$SENSORS" | grep 'error-code' | grep -oP '\[\K\d+(?=\])' || echo "0")
    if [ "$ERROR_CODE" != "0" ]; then
        echo "[$TIMESTAMP] SENSOR: Error code $ERROR_CODE"
    fi
    if [ "$exit_code" -eq 124 ]; then
        echo "[$TIMESTAMP] TIMEOUT: scanimage killed after ${timeout_s}s (feeder hang?)"
        hc "/fail" "scan timed out after ${timeout_s}s (feeder hang?)"
    elif [ "$exit_code" -ne 0 ]; then
        echo "[$TIMESTAMP] scanimage exited with code $exit_code"
    fi
}

# Percent of a page's paper area in mid-tones (15-80% brightness), leaving out
# the scanner's green-grey background. Letters score low: white paper, thin
# ink. Photos score high. Worked out on a small copy, so it is quick.
# Reads the pixels with awk: ImageMagick's -fx is slower, and Debian 13's build
# prints a stray line on stdout that broke the sum.
photo_score() {
    convert "$1" -sample 400x -colorspace sRGB -type TrueColor -depth 8 rgb:- |
        od -An -v -tu1 -w3 | awk '
        NF != 3 { next }
        {
            total++
            r = $1 - 192; g = $2 - 208; b = $3 - 192    # from #c0d0c0
            if (r*r + g*g + b*b <= 1248) next           # within 8%: background
            paper++
            light = (0.2126 * $1 + 0.7152 * $2 + 0.0722 * $3) / 255
            if (light > 0.15 && light < 0.80) mid++
        }
        END {
            if (!total) exit 1
            if (paper < 0.05 * total) print 0
            else printf "%d\n", 100 * mid / paper
        }' || { echo "photo check could not read $1" >&2; echo 0; }
}

# Tell Home Assistant (webhook trigger) that a document scan looked like photos.
notify_photo_suspect() {
    [ -n "$HA_WEBHOOK_URL" ] || return 0
    curl -fsS -m 10 -o /dev/null -X POST "$HA_WEBHOOK_URL" -H "Content-Type: application/json" \
        --data-raw "$(jq -nc --arg scan "$1" --arg pages "$2" --argjson score "$3" \
            '{event: "looks_like_photo", scan: $scan, pages: $pages, score: $score}')" \
        || echo "[$TIMESTAMP] Home Assistant webhook failed"
}

# Documents: clean up for reading and OCR, one PDF to Paperless.
# Don't use the driver's --swdeskew here: it works from the paper's top edge, and
# has turned a straight sheet by 13 degrees, losing part of the page. Paperless
# straightens pages from their text instead (PAPERLESS_OCR_DESKEW).
scan_documents() {
    SCAN_OUTPUT=$(timeout "$DOC_TIMEOUT" scanimage -d "$DEVICE" \
        --source "$SOURCE" \
        --resolution "$RESOLUTION" \
        --mode "$MODE" \
        --page-width 221 \
        --page-height 876 \
        --ald=yes \
        --swdespeck 2 \
        --format=tiff \
        --batch="$WORKDIR/page-%04d.tiff" \
        --batch-count=-1 2>&1)
    local scan_exit=$?
    echo "$SCAN_OUTPUT"
    check_scan "$scan_exit" "$DOC_TIMEOUT"

    PAGE_COUNT=$(ls "$WORKDIR"/page-*.tiff 2>/dev/null | wc -l)
    if [ "$PAGE_COUNT" -eq 0 ]; then
        echo "[$TIMESTAMP] No pages scanned (empty ADF?)"
        return
    fi

    OUTFILE="$OUTPUT_DIR/scan-$TIMESTAMP.pdf"

    # Safety net: keep an untouched copy of any page that looks like a photo,
    # before the clean-up below whitens it for good.
    if [ "$PHOTO_DETECT" -gt 0 ]; then
        local suspects="" best=0 score n f
        for f in "$WORKDIR"/page-*.tiff; do
            n=$(basename "$f" .tiff); n=$((10#${n#page-}))
            score=$(photo_score "$f")
            echo "[$TIMESTAMP] page $n photo score $score"
            if [ "$score" -ge "$PHOTO_DETECT" ]; then
                mkdir -p "$PHOTO_DIR/review"
                convert "$f" -quality 95 "$PHOTO_DIR/review/check-$TIMESTAMP-p$(printf %02d "$n").jpg"
                suspects="${suspects:+$suspects,}$n"
                [ "$score" -gt "$best" ] && best=$score
            fi
        done
        if [ -n "$suspects" ]; then
            echo "[$TIMESTAMP] Pages $suspects look like photos: untouched copies in $PHOTO_DIR/review"
            notify_photo_suspect "scan-$TIMESTAMP.pdf" "$suspects" "$best"
        fi
    fi

    for f in "$WORKDIR"/page-*.tiff; do
        # Trim scanner background, white balance, normalize, sharpen
        convert "$f" -bordercolor "#c0d0c0" -fuzz 8% -trim +repage \
            -white-threshold 88% -normalize -sharpen 0x1 "$f"
    done

    if convert "$WORKDIR"/page-*.tiff "$OUTFILE"; then
        echo "[$TIMESTAMP] Saved $PAGE_COUNT pages to $OUTFILE"
    else
        echo "[$TIMESTAMP] ERROR: Failed to create PDF"
        hc "/fail" "failed to create PDF for $PAGE_COUNT pages"
    fi
}

# Photos: no whitening, normalising, sharpening or despeckling. The scanner
# finds the top and bottom (--ald); photocrop.sh trims the sides, because the
# driver's --swcrop leaves a band of background beside a print fed against one
# side of the feeder. Every side becomes its own file.
scan_photos() {
    SCAN_OUTPUT=$(timeout "$PHOTO_TIMEOUT" scanimage -d "$DEVICE" \
        --source "$PHOTO_SOURCE" \
        --resolution "$PHOTO_RESOLUTION" \
        --mode Color \
        --page-width 221 \
        --page-height 876 \
        --ald=yes \
        --swdeskew=yes \
        --format=tiff \
        --batch="$WORKDIR/page-%04d.tiff" \
        --batch-count=-1 2>&1)
    local scan_exit=$?
    echo "$SCAN_OUTPUT"
    check_scan "$scan_exit" "$PHOTO_TIMEOUT"

    PAGE_COUNT=$(ls "$WORKDIR"/page-*.tiff 2>/dev/null | wc -l)
    if [ "$PAGE_COUNT" -eq 0 ]; then
        echo "[$TIMESTAMP] No photos scanned (empty ADF?)"
        return
    fi

    mkdir -p "$PHOTO_DIR"
    local duplex=0 i=0 saved=0 failed=0 name f
    case "$PHOTO_SOURCE" in *[Dd]uplex*) duplex=1 ;; esac
    local ext="$PHOTO_FORMAT"
    [ "$ext" = "jpeg" ] && ext=jpg

    # Trim the background from the sides. Both sides of a print are scanned at
    # full width, so the back is the front mirrored: a back that can't be
    # measured on its own (a blank card), or measures differently, takes the
    # front's box.
    local front_box="" box W
    for f in "$WORKDIR"/page-*.tiff; do
        i=$((i + 1))
        box=""
        if [ "$PHOTO_CROP" = "1" ]; then
            W=$(identify -format '%w' "$f" 2>/dev/null)
            if [ "$duplex" -eq 0 ] || [ $((i % 2)) -eq 1 ]; then
                box=$(photo_box "$f"); front_box=$box
            elif [ -n "$front_box" ]; then
                box=$(photo_box "$f")
                local fw=${front_box%%x*} bw=${box%%x*}
                if [ -z "$box" ] || [ $(( (bw - fw) * 100 / fw )) -gt 5 ] || [ $(( (fw - bw) * 100 / fw )) -gt 5 ]; then
                    box=$(mirror_box "$front_box" "$W")
                fi
            fi
            if [ -n "$box" ]; then
                convert "$f" -crop "$box" +repage "$f" || echo "[$TIMESTAMP] crop failed for page $i, kept whole"
                echo "[$TIMESTAMP] page $i cropped to $box"
            else
                echo "[$TIMESTAMP] page $i not cropped (no background found)"
            fi
        fi
    done

    i=0
    for f in "$WORKDIR"/page-*.tiff; do
        i=$((i + 1))
        if [ "$duplex" -eq 1 ]; then
            # Duplex pages come front, back, front, back...
            name=$(printf 'photo-%s-%02d-%s' "$TIMESTAMP" $(( (i + 1) / 2 )) \
                "$([ $((i % 2)) -eq 1 ] && echo front || echo back)")
        else
            name=$(printf 'photo-%s-%02d' "$TIMESTAMP" "$i")
        fi
        # Write under a hidden name, then rename, so a library watching the
        # folder never picks up a half-written file.
        local tmp="$PHOTO_DIR/.$name.$ext.part"
        local ok=1
        if [ "$ext" = "tiff" ] || [ "$ext" = "tif" ]; then
            convert "$f" -compress lzw "tiff:$tmp" || ok=0
        else
            convert "$f" -quality "$PHOTO_QUALITY" "jpg:$tmp" || ok=0
        fi
        if [ "$ok" -eq 1 ] && mv -f "$tmp" "$PHOTO_DIR/$name.$ext"; then
            saved=$((saved + 1))
        else
            rm -f "$tmp"
            failed=$((failed + 1))
        fi
    done

    echo "[$TIMESTAMP] Saved $saved photo images to $PHOTO_DIR"
    if [ "$failed" -gt 0 ]; then
        echo "[$TIMESTAMP] ERROR: $failed photo images failed to save"
        hc "/fail" "$failed photo images failed to save"
    fi

    if immich_enabled; then
        local waiting
        waiting=$(upload_pending)
        if [ "$waiting" -gt 0 ]; then
            echo "[$TIMESTAMP] $waiting photo files waiting for Immich, retrying every ${IMMICH_RETRY}s"
            hc "/fail" "$waiting photo files could not be uploaded to Immich"
        fi
    fi
}

while true; do
# Wait for the scanner to appear. It drops off USB in standby (flaps closed).
echo "Waiting for scanner..."
while true; do
    DEVICE=$(scanimage -L 2>/dev/null | grep -oP "fujitsu:[^'\`]+" || true)
    if [ -n "$DEVICE" ]; then
        echo "Found scanner: $DEVICE"
        break
    fi
    alive "scanner in standby"
    sleep 5
done

# Poll for button press
LAST_OK=$(date +%s)
while true; do
    NOW=$(date +%s)
    OPTIONS=$(scanimage -d "$DEVICE" -A 2>/dev/null || true)
    if [ -n "$OPTIONS" ]; then
        LAST_OK=$NOW
        alive "scanner attached: $DEVICE"
    elif [ $((NOW - LAST_OK)) -ge "$LOST_AFTER" ]; then
        echo "Scanner not answering for ${LOST_AFTER}s (standby?), waiting for it again"
        break
    else
        touch "$ALIVE_FILE"
    fi
    BUTTON=$(echo "$OPTIONS" | grep -- '--scan' | grep -oP '\[\K(yes|no)(?=\])' || true)

    if [ "$BUTTON" = "yes" ]; then
        TIMESTAMP=$(date +"%Y%m%d-%H%M%S")
        WORKDIR=$(mktemp -d)
        SCAN_MODE=$(get_mode)
        echo "[$TIMESTAMP] Scan button pressed — scanning ($SCAN_MODE mode)..."

        # Long photo scans outlast the healthcheck window; keep it fed.
        ( while sleep 20; do touch "$ALIVE_FILE"; done ) &
        FEEDER=$!

        if [ "$SCAN_MODE" = "photo" ]; then
            scan_photos
        else
            scan_documents
        fi

        kill "$FEEDER" 2>/dev/null
        wait "$FEEDER" 2>/dev/null

        rm -rf "$WORKDIR"
        # The scan held up polling; the scanner was answering throughout.
        LAST_OK=$(date +%s)
        touch "$ALIVE_FILE"

        # Debounce — ignore button for a few seconds
        sleep "$DEBOUNCE"
    fi

    sleep "$POLL_INTERVAL"
done
done
