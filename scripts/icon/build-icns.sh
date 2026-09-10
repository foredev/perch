#!/bin/bash
# Renders the icon at every size macOS asks for and packs it into Resources/Perch.icns.
#
# Two sources, because both are worth keeping:
#   PERCH_ICON=faceted (default)  the supplied artwork in Resources/icon-source
#   PERCH_ICON=drawn              the Core Graphics drawing in make-icon.swift
# PERCH_ICON_PLATE=dark (default) | light | none chooses the backing plate for faceted.
# PERCH_ICON_FLIP=flip mirrors the fish horizontally (default: flip, so it faces left).
# PERCH_ICON_HALO=halo|plain draws a pale outline behind the fish. On by default for the
# dark plate, where the artwork's dark teal outlines would otherwise disappear into it --
# which made the dorsal fin's crest look cut off flat.
# PERCH_ICON_MARGIN sets the clear space around the fish, in points of a 1024 icon
# (default 150). macOS masks the icon itself and darkens the plate edges, so artwork
# close to the edge reads as cramped even when it is not actually clipped.
set -euo pipefail

cd "$(dirname "$0")/../.."

SOURCE="${PERCH_ICON:-faceted}"
PLATE="${PERCH_ICON_PLATE:-dark}"
FLIP="${PERCH_ICON_FLIP:-flip}"
MARGIN="${PERCH_ICON_MARGIN:-150}"
if [ "$PLATE" = "dark" ]; then
    HALO="${PERCH_ICON_HALO:-halo}"
else
    HALO="${PERCH_ICON_HALO:-plain}"
fi
ARTWORK="Resources/icon-source/perch-faceted.png"

ICONSET="$(mktemp -d)/Perch.iconset"
mkdir -p "$ICONSET"

render() {
    local size="$1" name="$2"
    case "$SOURCE" in
        faceted)
            swift scripts/icon/compose-icon.swift "$ARTWORK" "$ICONSET/icon_$name.png" "$size" "$PLATE" "$FLIP" "$HALO" "$MARGIN" >/dev/null
            ;;
        drawn)
            swift scripts/icon/make-icon.swift "$ICONSET/icon_$name.png" "$size" >/dev/null
            ;;
        *)
            printf 'unknown PERCH_ICON: %s\n' "$SOURCE" >&2
            exit 2
            ;;
    esac
}

# iconutil expects exactly these names.
render 16    16x16
render 32    16x16@2x
render 32    32x32
render 64    32x32@2x
render 128   128x128
render 256   128x128@2x
render 256   256x256
render 512   256x256@2x
render 512   512x512
render 1024  512x512@2x

iconutil --convert icns "$ICONSET" --output Resources/Perch.icns
rm -rf "$(dirname "$ICONSET")"
printf 'wrote Resources/Perch.icns from %s (plate %s, %s, %s, margin %s) (%s)\n' \
    "$SOURCE" "$PLATE" "$FLIP" "$HALO" "$MARGIN" "$(du -h Resources/Perch.icns | cut -f1)"
