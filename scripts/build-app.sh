#!/bin/bash
# Builds dist/Perch.app: a release binary wrapped in an ad-hoc signed bundle.
#
# PERCH_VARIANT chooses which of Perch's two identities the bundle gets, so the App Store
# build and a local build can live side by side on one Mac without sharing data,
# passwords or identity:
#
#   dev (default)  "Perch Dev", bundle ID dev.fore.perch.dev, the icon with a DEV badge.
#                  Its own sandbox container and Keychain service; no container migration.
#   store          "Perch", bundle ID dev.fore.perch, exactly Resources/Info.plist. Only
#                  this one carries container-migration.plist. scripts/release.sh builds it.
#
# Both are written to dist/Perch.app.
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIGURATION="${CONFIGURATION:-release}"
VARIANT="${PERCH_VARIANT:-dev}"
APP="dist/Perch.app"
CONTENTS="$APP/Contents"

STORE_BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw Resources/Info.plist)"
case "$VARIANT" in
    store)
        BUNDLE_ID="$STORE_BUNDLE_ID"
        BUNDLE_NAME="$(plutil -extract CFBundleName raw Resources/Info.plist)"
        ICON="Resources/Perch.icns"
        ;;
    dev)
        BUNDLE_ID="$STORE_BUNDLE_ID.dev"
        BUNDLE_NAME="Perch Dev"
        ICON="Resources/PerchDev.icns"
        ;;
    *)
        printf 'error: PERCH_VARIANT must be dev or store, not %s\n' "$VARIANT" >&2
        exit 2
        ;;
esac

printf 'Building Perch, variant %s: %s (%s), %s, arm64...\n' "$VARIANT" "$BUNDLE_NAME" "$BUNDLE_ID" "$CONFIGURATION"
swift build -c "$CONFIGURATION" --arch arm64

BINARY="$(swift build -c "$CONFIGURATION" --arch arm64 --show-bin-path)/Perch"
[ -x "$BINARY" ] || { printf 'error: no binary at %s\n' "$BINARY" >&2; exit 1; }

printf 'Assembling %s...\n' "$APP"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$BINARY" "$CONTENTS/MacOS/Perch"

# Record the SDK Perch was really built with. SwiftPM links with the deployment target
# as the SDK version too (sdk 15.0), and AppKit decides from that version which design
# an app gets: a binary that claims SDK 15 runs in compatibility mode on macOS 26 and
# later, with no Liquid Glass in its toolbar, sidebar or controls.
MIN_OS="$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
vtool -set-build-version macos "$MIN_OS" "$SDK_VERSION" -replace \
    -output "$CONTENTS/MacOS/Perch" "$CONTENTS/MacOS/Perch"
cp Resources/Info.plist "$CONTENTS/Info.plist"
# Resources/Info.plist holds the store values; a dev bundle rewrites only its own copy.
if [ "$VARIANT" = dev ]; then
    plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$CONTENTS/Info.plist"
    plutil -replace CFBundleName -string "$BUNDLE_NAME" "$CONTENTS/Info.plist"
    plutil -replace CFBundleDisplayName -string "$BUNDLE_NAME" "$CONTENTS/Info.plist"
fi
printf 'APPL????' > "$CONTENTS/PkgInfo"
# Either variant's icon goes in as Perch.icns, so CFBundleIconFile and CFBundleIconName
# stay "Perch" in both.
if [ -f "$ICON" ]; then
    cp "$ICON" "$CONTENTS/Resources/Perch.icns"
else
    printf 'warning: no %s; the bundle has no icon (make icon draws it)\n' "$ICON" >&2
fi

# The App Store also wants the icon in a compiled asset catalog (Assets.car), named by
# CFBundleIconName. Build one from the same icns so the two never drift. actool comes with
# Xcode; without it a local build still works, but make release refuses the bundle.
if ! [ -f "$ICON" ]; then
    : # Already warned about above.
elif xcrun --find actool >/dev/null 2>&1; then
    ./scripts/icon/compile-catalog.sh "$ICON" "$CONTENTS/Resources"
else
    printf 'warning: actool (Xcode) not found; the bundle has no Assets.car and cannot go to the App Store\n' >&2
fi

# The licenses of everything Perch includes, shown in the About window.
cp Resources/Acknowledgements.txt "$CONTENTS/Resources/Acknowledgements.txt"

# Tells macOS to move the pre-sandbox ~/Library/Application Support/Perch into the
# container on first launch, so existing broker profiles survive the move to the sandbox.
# Only the store build migrates. A dev build doing it would empty the folder the
# unsandboxed `make run` uses, and the move happens only once, into whichever container
# launches first.
if [ "$VARIANT" = store ]; then
    cp Resources/container-migration.plist "$CONTENTS/Resources/container-migration.plist"
    plutil -lint "$CONTENTS/Resources/container-migration.plist" >/dev/null
fi

plutil -lint "$CONTENTS/Info.plist" >/dev/null

# Signing identity.
#
# An ad-hoc signature has no stable code identity: any change to the bundle gives it a
# new code hash, and macOS ties Keychain ACLs to that hash. So "Always Allow" on a
# password prompt only ever applies to the exact build that asked, and the prompt
# returns after every rebuild.
#
# Set PERCH_SIGN_IDENTITY to a code-signing certificate to fix that -- a self-signed one
# is enough, since the identity only has to be *stable*, not trusted by Apple. See
# docs/development.md, section "Keychain prompts on every build".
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
printf '\nBuilt %s (%s): variant %s, %s, bundle ID %s\n' \
    "$APP" "$(du -sh "$APP" | cut -f1)" "$VARIANT" "$BUNDLE_NAME" "$BUNDLE_ID"
printf 'Run it with: open %s\n' "$APP"
