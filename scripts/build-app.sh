#!/bin/bash
# Builds dist/Perch.app: a release binary wrapped in an ad-hoc signed bundle.
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIGURATION="${CONFIGURATION:-release}"
APP="dist/Perch.app"
CONTENTS="$APP/Contents"

printf 'Building Perch (%s, arm64)...\n' "$CONFIGURATION"
swift build -c "$CONFIGURATION" --arch arm64

BINARY="$(swift build -c "$CONFIGURATION" --arch arm64 --show-bin-path)/Perch"
[ -x "$BINARY" ] || { printf 'error: no binary at %s\n' "$BINARY" >&2; exit 1; }

printf 'Assembling %s...\n' "$APP"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$BINARY" "$CONTENTS/MacOS/Perch"
cp Resources/Info.plist "$CONTENTS/Info.plist"
printf 'APPL????' > "$CONTENTS/PkgInfo"
[ -f Resources/Perch.icns ] && cp Resources/Perch.icns "$CONTENTS/Resources/Perch.icns"

plutil -lint "$CONTENTS/Info.plist" >/dev/null

# Ad-hoc signature: enough for local use, and required for Keychain access to persist
# across rebuilds. Notarization would replace "-" with a Developer ID identity.
printf 'Signing (ad-hoc)...\n'
codesign --force --sign - \
    --entitlements Resources/Perch.entitlements \
    --options runtime \
    --timestamp=none \
    "$APP"

codesign --verify --deep --strict "$APP"
printf '\nBuilt %s (%s)\n' "$APP" "$(du -sh "$APP" | cut -f1)"
printf 'Run it with: open %s\n' "$APP"
