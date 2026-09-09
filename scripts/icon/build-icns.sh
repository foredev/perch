#!/bin/bash
# Renders the icon at every size macOS asks for and packs it into Resources/Perch.icns.
set -euo pipefail

cd "$(dirname "$0")/../.."

ICONSET="$(mktemp -d)/Perch.iconset"
mkdir -p "$ICONSET"

# iconutil expects exactly these names.
render() {
    swift scripts/icon/make-icon.swift "$ICONSET/icon_$2.png" "$1" >/dev/null
}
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
printf 'wrote Resources/Perch.icns (%s)\n' "$(du -h Resources/Perch.icns | cut -f1)"
