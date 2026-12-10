#!/bin/bash
# Hands scanned photos to Immich, as Paperless takes documents from its consume
# folder: each file is uploaded, and deleted here only once Immich has it.
# Files that fail stay in PHOTO_DIR and are retried.
#
# Needs IMMICH_URL (e.g. http://immich:2283) and IMMICH_API_KEY with the
# asset.upload and stack.create permissions (albumAsset.create too when
# IMMICH_ALBUM_ID is set). Without them, photos simply stay in PHOTO_DIR.

IMMICH_URL="${IMMICH_URL:-}"
IMMICH_API_KEY="${IMMICH_API_KEY:-}"
IMMICH_ALBUM_ID="${IMMICH_ALBUM_ID:-}"
IMMICH_RETRY="${IMMICH_RETRY:-300}"
LAST_UPLOAD_TRY=0

immich_enabled() {
    [ -n "$IMMICH_URL" ] && [ -n "$IMMICH_API_KEY" ]
}

# POST JSON to the Immich API; prints the response body, fails on HTTP errors.
immich_json() {
    curl -fsS -m 30 -X "$1" "${IMMICH_URL%/}/api$2" \
        -H "x-api-key: $IMMICH_API_KEY" \
        -H "Content-Type: application/json" -H "Accept: application/json" \
        --data-raw "$3"
}

# Upload one file; prints the asset id (new or, for a re-upload, existing).
immich_upload_file() {
    local f=$1 base ts when
    base=$(basename "$f")
    # photo-YYYYmmdd-HHMMSS-... : the scan time, as the file's date.
    ts=$(echo "$base" | grep -oP '^photo-\K\d{8}-\d{6}')
    if [ -n "$ts" ]; then
        when=$(date -d "${ts:0:4}-${ts:4:2}-${ts:6:2} ${ts:9:2}:${ts:11:2}:${ts:13:2}" +%Y-%m-%dT%H:%M:%S%:z)
    else
        when=$(date -r "$f" +%Y-%m-%dT%H:%M:%S%:z)
    fi
    curl -fsS -m 300 -X POST "${IMMICH_URL%/}/api/assets" \
        -H "x-api-key: $IMMICH_API_KEY" -H "Accept: application/json" \
        -F "assetData=@$f" \
        --form-string "filename=$base" \
        --form-string "fileCreatedAt=$when" \
        --form-string "fileModifiedAt=$when" \
        | jq -er '.id'
}

# Upload everything waiting in PHOTO_DIR, one print (front and back) at a
# time. Prints how many files are still waiting.
upload_pending() {
    LAST_UPLOAD_TRY=$(date +%s)
    immich_enabled || { echo 0; return; }
    local waiting=0 group files f id ids ok

    # Groups: photo-<time>-<nn> with -front/-back, or a single-sided file.
    for group in $(ls "$PHOTO_DIR" 2>/dev/null | grep -E '^photo-.*\.(jpg|tiff?)$' \
            | sed -E 's/-(front|back)?\.(jpg|tiff?)$//; s/\.(jpg|tiff?)$//' | sort -u); do
        # Front first so it becomes the primary of the stack (not ls: it sorts).
        files=""
        for f in "$PHOTO_DIR/$group"-front.* "$PHOTO_DIR/$group"-back.* "$PHOTO_DIR/$group".*; do
            [ -f "$f" ] && files="$files $f"
        done
        ids=() ok=1
        for f in $files; do
            if id=$(immich_upload_file "$f"); then
                ids+=("$id")
            else
                ok=0
                echo "Immich upload failed for $(basename "$f"), will retry" >&2
                break
            fi
        done
        if [ "$ok" -eq 0 ]; then
            waiting=$((waiting + $(echo "$files" | wc -w)))
            continue
        fi

        if [ "${#ids[@]}" -ge 2 ]; then
            immich_json POST /stacks "$(printf '%s\n' "${ids[@]}" | jq -Rsc '{assetIds: split("\n")[:-1]}')" >/dev/null \
                || echo "Immich: couldn't stack $group (photos are uploaded)" >&2
        fi
        if [ -n "$IMMICH_ALBUM_ID" ]; then
            immich_json PUT "/albums/$IMMICH_ALBUM_ID/assets" "$(printf '%s\n' "${ids[@]}" | jq -Rsc '{ids: split("\n")[:-1]}')" >/dev/null \
                || echo "Immich: couldn't add $group to the album (photos are uploaded)" >&2
        fi
        # Immich has them: clear them from the queue.
        rm -f $files
        echo "Immich: uploaded $group (${#ids[@]} files)" >&2
    done
    echo "$waiting"
}
