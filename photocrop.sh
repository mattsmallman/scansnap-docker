#!/bin/bash
# Crop a scanned print to its own edges.
#
# The scanner's background is almost perfectly even, while a print, front or
# back, never is: grain, card texture, ink, the picture itself. So a column of
# pixels that crosses the print varies, and one that only crosses background
# hardly does. The print is the longest run of varying columns. A white patch
# in the background (the scanner's backing) forms its own short run and is
# left out. Only the sides are cropped: the scanner's length detection already
# finds the top and bottom, and rows can't be judged this way (an even sky or
# a plain border looks like background).
#
#   photo_box FILE        prints WxH+X+Y of the print in FILE, or nothing
#   mirror_box BOX W      the same box on the other side of the print (backs)

# A column or row "varies" above this standard deviation (0-1 scale).
PHOTO_CROP_SD="${PHOTO_CROP_SD:-0.02}"
# Work on a copy this many times smaller: quicker, and evens out noise.
PHOTO_CROP_SCALE="${PHOTO_CROP_SCALE:-4}"

# stdin: a plain PGM (P2) of means then one of squared means, same length.
# Prints the start and length of the longest run whose standard deviation is
# above the threshold, bridging dips of up to 1% of the length.
_longest_run() {
    awk -v t="$PHOTO_CROP_SD" '
        { for (i = 1; i <= NF; i++) tok[++n] = $i }
        END {
            # Two P2 images: P2 w h max values...
            p = 1
            for (img = 0; img < 2; img++) {
                p++; w = tok[p++]; h = tok[p++]; mx = tok[p++]
                for (i = 0; i < w * h; i++) v[img, i] = tok[p++] / mx
                len = w * h
            }
            gap = int(len / 100) + 1
            best = 0; bs = 0; s = -1; last = -1
            for (i = 0; i < len; i++) {
                var = v[1, i] - v[0, i] * v[0, i]
                sd = var > 0 ? sqrt(var) : 0
                if (sd > t) {
                    if (s < 0 || i - last > gap) s = i
                    last = i
                    if (last - s + 1 > best) { best = last - s + 1; bs = s }
                }
            }
            print bs, best
        }'
}

# Column (or row) profile of an image: means then squared means, as P2.
_profile() {
    local img=$1 geom=$2
    convert "$img" -scale "$geom" -depth 16 -compress none pgm:-
    convert "$img" \( +clone \) -compose multiply -composite -scale "$geom" -depth 16 -compress none pgm:-
}

photo_box() {
    local in=$1 W H w h small x0 cw
    read -r W H < <(identify -format '%w %h\n' "$in" 2>/dev/null | head -1) || return 0
    [ -n "$W" ] || return 0
    w=$((W / PHOTO_CROP_SCALE)); h=$((H / PHOTO_CROP_SCALE))
    [ "$w" -ge 20 ] && [ "$h" -ge 20 ] || return 0
    small=$(mktemp --suffix=.png)
    convert "$in" -colorspace gray -resize "${w}x${h}!" "$small" || { rm -f "$small"; return 0; }

    read -r x0 cw < <(_profile "$small" "${w}x1!" | _longest_run)
    rm -f "$small"

    # Nothing found, or implausibly narrow: leave the scan uncropped.
    [ "${cw:-0}" -ge $((w / 5)) ] || return 0

    # Back to full size, one small pixel wider each way so the edge is kept.
    local s=$PHOTO_CROP_SCALE X CW
    X=$(( (x0 - 1) * s )); [ "$X" -ge 0 ] || X=0
    CW=$(( (cw + 2) * s ))
    [ $((X + CW)) -le "$W" ] || CW=$((W - X))
    echo "${CW}x${H}+${X}+0"
}

# The back of a print is its front mirrored left to right.
mirror_box() {
    local box=$1 W=$2 cw ch x y
    IFS='x+' read -r cw ch x y <<<"$box"
    x=$((W - x - cw)); [ "$x" -ge 0 ] || x=0
    echo "${cw}x${ch}+${x}+${y}"
}
