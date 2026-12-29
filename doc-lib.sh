#!/bin/bash
# Scans and PDFs of any length: a time limit that restarts with every page, and
# a PDF built one page at a time.

# run_scan <seconds> <command...>: runs scanimage, and stops it once no new page
# has arrived for that long (a feeder hang). Returns 124 then, otherwise the
# command's own exit code. Pages are counted in WORKDIR.
run_scan() {
    local idle=$1 pid seen=-1 n last
    shift
    "$@" 2>&1 &
    pid=$!
    last=$SECONDS
    while kill -0 "$pid" 2>/dev/null; do
        n=$(find "$WORKDIR" -name 'page-*.tiff' | wc -l)
        if [ "$n" -ne "$seen" ]; then
            seen=$n
            last=$SECONDS
        elif [ $((SECONDS - last)) -ge "$idle" ]; then
            # scanimage stops the scanner cleanly on the first TERM.
            kill -TERM "$pid" 2>/dev/null
            wait "$pid"
            return 124
        fi
        sleep 0.5
    done
    wait "$pid"
}

# build_pdf <output.pdf>: cleans up each page in WORKDIR and joins them, in
# order, into one PDF. ImageMagick only ever holds one page, because it has a
# fixed allowance that about 60 pages use up. The PDF appears under its real
# name only once it is complete, with every page in it.
build_pdf() {
    local out=$1 part f page count want=0
    part="$(dirname "$out")/.$(basename "$out").part"
    for f in "$WORKDIR"/page-*.tiff; do
        page="${f%.tiff}.pdf"
        # Trim scanner background, white balance, normalize, sharpen
        if ! convert "$f" -bordercolor "#c0d0c0" -fuzz 8% -trim +repage \
                -white-threshold 88% -normalize -sharpen 0x1 -alpha off -depth 8 -compress zip "$page"; then
            echo "Could not process $(basename "$f")"
            return 1
        fi
        want=$((want + 1))
    done
    # Exit code 3 is "worked, with warnings"; the page count decides.
    qpdf --stream-data=preserve --empty --pages "$WORKDIR"/page-*.pdf -- "$part"
    count=$(qpdf --show-npages "$part" 2>/dev/null)
    if [ "$count" != "$want" ]; then
        echo "The PDF has ${count:-no} pages, not $want"
        rm -f "$part"
        return 1
    fi
    mv -f "$part" "$out" || { rm -f "$part"; return 1; }
}

# keep_pages <name>: saves the untouched scans of a document that could not be
# made into a PDF. If even that fails, WORKDIR is left alone (KEEP_WORKDIR).
keep_pages() {
    local dir="$PHOTO_DIR/failed/$1"
    if mkdir -p "$dir" && cp "$WORKDIR"/page-*.tiff "$dir/"; then
        echo "The scanned pages are kept in $dir"
    else
        # shellcheck disable=SC2034  # read by scan-loop.sh
        KEEP_WORKDIR=1
        echo "The scanned pages are still in $WORKDIR, inside the container"
    fi
}
