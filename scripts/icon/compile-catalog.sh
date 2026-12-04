#!/bin/bash
# Compiles an .icns into an asset catalog: writes OUT_DIR/Assets.car with the icon as the
# app icon named "Perch" (what CFBundleIconName points at).
#
#   scripts/icon/compile-catalog.sh ICNS OUT_DIR
#
# scripts/build-app.sh uses it for the bundle, and Tests/scripts/test-build-app.sh uses it
# to check that the bundle's catalog was compiled from the right icon. Needs actool, which
# comes with Xcode.
set -euo pipefail

if [ "$#" -ne 2 ]; then
    printf 'usage: %s ICNS OUT_DIR\n' "$0" >&2
    exit 2
fi
ICNS="$1"
OUT="$2"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
APPICONSET="$WORK/Assets.xcassets/Perch.appiconset"
mkdir -p "$APPICONSET" "$WORK/out" "$OUT"
iconutil -c iconset -o "$WORK/Perch.iconset" "$ICNS"
cp "$WORK"/Perch.iconset/*.png "$APPICONSET/"
{
    printf '{"images":['
    sep=''
    for size in 16 32 128 256 512; do
        for scale in 1 2; do
            name="icon_${size}x${size}"
            [ "$scale" = 2 ] && name="${name}@2x"
            printf '%s{"idiom":"mac","size":"%sx%s","scale":"%sx","filename":"%s.png"}' \
                "$sep" "$size" "$size" "$scale" "$name"
            sep=','
        done
    done
    printf '],"info":{"version":1,"author":"xcode"}}\n'
} > "$APPICONSET/Contents.json"
printf '{"info":{"version":1,"author":"xcode"}}\n' > "$WORK/Assets.xcassets/Contents.json"
xcrun actool "$WORK/Assets.xcassets" \
    --compile "$WORK/out" \
    --platform macosx \
    --minimum-deployment-target 15.0 \
    --app-icon Perch \
    --output-partial-info-plist "$WORK/partial.plist" \
    --errors --warnings >/dev/null
cp "$WORK/out/Assets.car" "$OUT/Assets.car"
