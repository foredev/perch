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

# The App Store also wants the icon in a compiled asset catalog (Assets.car), named by
# CFBundleIconName. Build one from Perch.icns so the two never drift. actool comes with
# Xcode; without it a local build still works, but make release refuses the bundle.
if [ -f Resources/Perch.icns ] && xcrun --find actool >/dev/null 2>&1; then
    CATALOG_WORK="$(mktemp -d)"
    trap 'rm -rf "$CATALOG_WORK"' EXIT
    APPICONSET="$CATALOG_WORK/Assets.xcassets/Perch.appiconset"
    mkdir -p "$APPICONSET" "$CATALOG_WORK/out"
    iconutil -c iconset -o "$CATALOG_WORK/Perch.iconset" Resources/Perch.icns
    cp "$CATALOG_WORK"/Perch.iconset/*.png "$APPICONSET/"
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
    printf '{"info":{"version":1,"author":"xcode"}}\n' > "$CATALOG_WORK/Assets.xcassets/Contents.json"
    xcrun actool "$CATALOG_WORK/Assets.xcassets" \
        --compile "$CATALOG_WORK/out" \
        --platform macosx \
        --minimum-deployment-target 15.0 \
        --app-icon Perch \
        --output-partial-info-plist "$CATALOG_WORK/partial.plist" \
        --errors --warnings >/dev/null
    cp "$CATALOG_WORK/out/Assets.car" "$CONTENTS/Resources/Assets.car"
else
    printf 'warning: actool (Xcode) not found; the bundle has no Assets.car and cannot go to the App Store\n' >&2
fi

# The licenses of everything Perch includes, shown in the About window.
cp Resources/Acknowledgements.txt "$CONTENTS/Resources/Acknowledgements.txt"

# Tells macOS to move the pre-sandbox ~/Library/Application Support/Perch into the
# container on first launch, so existing broker profiles survive the move to the sandbox.
cp Resources/container-migration.plist "$CONTENTS/Resources/container-migration.plist"

plutil -lint "$CONTENTS/Info.plist" >/dev/null
plutil -lint "$CONTENTS/Resources/container-migration.plist" >/dev/null

# Signing identity.
#
# An ad-hoc signature has no stable code identity: any change to the bundle gives it a
# new code hash, and macOS ties Keychain ACLs to that hash. So "Always Allow" on a
# password prompt only ever applies to the exact build that asked, and the prompt
# returns after every rebuild.
#
# Set PERCH_SIGN_IDENTITY to a code-signing certificate to fix that -- a self-signed one
# is enough, since the identity only has to be *stable*, not trusted by Apple. See the
# README section "Keychain prompts on every build".
IDENTITY="${PERCH_SIGN_IDENTITY:--}"
if [ "$IDENTITY" = "-" ]; then
    printf 'Signing (ad-hoc; Keychain will re-prompt after each rebuild)...\n'
else
    printf 'Signing as %s...\n' "$IDENTITY"
fi
codesign --force --sign "$IDENTITY" \
    --entitlements Resources/Perch.entitlements \
    --options runtime \
    --timestamp=none \
    "$APP"

codesign --verify --deep --strict "$APP"
printf '\nBuilt %s (%s)\n' "$APP" "$(du -sh "$APP" | cut -f1)"
printf 'Run it with: open %s\n' "$APP"
