#!/bin/bash
# Verifies scripts/build-app.sh produces a launchable, signed bundle.
#
# It builds the default variant, Perch Dev. The store variant differs only in its
# identity, icon and container-migration.plist, and scripts/release.sh asserts those.
set -euo pipefail

cd "$(dirname "$0")/../.."
FAILED=0

check() {
    if eval "$2" >/dev/null 2>&1; then
        printf '  ok   %s\n' "$1"
    else
        printf '  FAIL %s\n' "$1"
        FAILED=1
    fi
}

printf 'Checking the icons:\n'
check "dev icon is committed"         "[ -s Resources/PerchDev.icns ]"
check "dev icon differs from Perch's" "! cmp -s Resources/Perch.icns Resources/PerchDev.icns"

printf 'Building Perch.app (dev variant)...\n'
env -u PERCH_VARIANT ./scripts/build-app.sh >/dev/null

APP="dist/Perch.app"
printf 'Checking bundle:\n'
check "executable exists"            "[ -x '$APP/Contents/MacOS/Perch' ]"
check "executable is arm64"          "lipo -archs '$APP/Contents/MacOS/Perch' | grep arm64"
check "Info.plist is valid"          "plutil -lint '$APP/Contents/Info.plist'"
check "bundle id is dev.fore.perch.dev" "[ \"\$(plutil -extract CFBundleIdentifier raw '$APP/Contents/Info.plist')\" = 'dev.fore.perch.dev' ]"
check "bundle name is Perch Dev"     "[ \"\$(plutil -extract CFBundleName raw '$APP/Contents/Info.plist')\" = 'Perch Dev' ]"
check "display name is Perch Dev"    "[ \"\$(plutil -extract CFBundleDisplayName raw '$APP/Contents/Info.plist')\" = 'Perch Dev' ]"
check "source Info.plist is the store's" "[ \"\$(plutil -extract CFBundleIdentifier raw Resources/Info.plist)\" = 'dev.fore.perch' ]"
check "minimum system is 15.0"       "[ \"\$(plutil -extract LSMinimumSystemVersion raw '$APP/Contents/Info.plist')\" = '15.0' ]"
check "code signature verifies"      "codesign --verify --deep --strict '$APP'"
check "hardened runtime enabled"     "codesign -d --verbose=4 '$APP' 2>&1 | grep 'flags=.*runtime'"
check "no secrets in bundle"         "! grep -rl 'hunter2' '$APP'"
check "no restricted entitlements"   "! codesign -d --entitlements - '$APP' 2>&1 | grep keychain-access-groups"
check "app sandbox entitlement set"  "codesign -d --entitlements - --xml '$APP' 2>/dev/null | grep -o '<key>com.apple.security.app-sandbox</key><true/>'"
check "user-selected read entitlement" "codesign -d --entitlements - --xml '$APP' 2>/dev/null | grep -o '<key>com.apple.security.files.user-selected.read-only</key><true/>'"
check "bookmarks entitlement set"    "codesign -d --entitlements - --xml '$APP' 2>/dev/null | grep -o '<key>com.apple.security.files.bookmarks.app-scope</key><true/>'"
check "no container migration in dev" "[ ! -e '$APP/Contents/Resources/container-migration.plist' ]"
check "migration plist is valid"     "plutil -lint Resources/container-migration.plist"
check "migration moves Perch folder" "[ \"\$(plutil -extract Move.0 raw Resources/container-migration.plist)\" = '\${ApplicationSupport}/Perch' ]"
check "icon is in the bundle"       "[ -s '$APP/Contents/Resources/Perch.icns' ]"
check "bundle icon is the dev icon" "cmp -s Resources/PerchDev.icns '$APP/Contents/Resources/Perch.icns'"
check "asset catalog is bundled"   "[ -s '$APP/Contents/Resources/Assets.car' ]"
check "asset catalog has the icon" "xcrun assetutil --info '$APP/Contents/Resources/Assets.car' | grep -q '\"Name\" : \"Perch\"'"

# macOS shows the Assets.car icon (CFBundleIconName) in the Dock and Finder, not the
# .icns, and both variants name it "Perch". So compile reference catalogs from each icns
# and compare the per-image digests: the bundle's must match the dev icon's, not Perch's.
CATALOGS="$(mktemp -d)"
catalog_digests() {
    xcrun assetutil --info "$1" | grep -E '"(RenditionName|SHA1Digest)"'
}
./scripts/icon/compile-catalog.sh Resources/PerchDev.icns "$CATALOGS/dev"
./scripts/icon/compile-catalog.sh Resources/Perch.icns "$CATALOGS/store"
check "asset catalog is the dev icon" "[ \"\$(catalog_digests '$APP/Contents/Resources/Assets.car')\" = \"\$(catalog_digests '$CATALOGS/dev/Assets.car')\" ]"
check "asset catalog is not Perch's" "[ \"\$(catalog_digests '$APP/Contents/Resources/Assets.car')\" != \"\$(catalog_digests '$CATALOGS/store/Assets.car')\" ]"
rm -rf "$CATALOGS"
check "acknowledgements bundled"    "[ -s '$APP/Contents/Resources/Acknowledgements.txt' ]"
check "acknowledgements are current" "./scripts/acknowledgements.sh --check"
check "Info.plist names the icon"    "[ \"\$(plutil -extract CFBundleIconFile raw '$APP/Contents/Info.plist')\" = 'Perch' ]"

# A bundle can sign cleanly and still be refused by launchd, so actually launch it.
#
# Not dist/Perch.app itself, though: that is Perch Dev, and launching it would create or
# use the developer's own ~/Library/Containers/dev.fore.perch.dev. So launch a copy under
# a test bundle ID: it gets its own empty container and touches no real data. (A dev
# bundle has no container-migration.plist, so the copy cannot move
# ~/Library/Application Support/Perch either; the check below makes sure of that.)
TEST_ID="dev.fore.perch.bundletest"
SCRATCH="$(mktemp -d)"
TEST_APP="$SCRATCH/Perch.app"
TEST_BINARY="$TEST_APP/Contents/MacOS/Perch"
cleanup() {
    pkill -f "$TEST_BINARY" >/dev/null 2>&1 || true
    rm -rf "$SCRATCH"
}
trap cleanup EXIT

cp -R "$APP" "$TEST_APP"
plutil -replace CFBundleIdentifier -string "$TEST_ID" "$TEST_APP/Contents/Info.plist"
# Editing the bundle breaks its signature, so sign the copy again with the same
# entitlements and hardened runtime, keeping it as close to the real bundle as possible.
codesign --force --sign - \
    --entitlements Resources/Perch.entitlements \
    --options runtime \
    --timestamp=none \
    "$TEST_APP" >/dev/null 2>&1

printf 'Launching a copy as %s (no container migration):\n' "$TEST_ID"
if [ -e "$TEST_APP/Contents/Resources/container-migration.plist" ]; then
    printf '  FAIL the test copy still carries container-migration.plist; not launching\n'
    FAILED=1
elif open -n "$TEST_APP"; then
    sleep 3
    # Match the copy's own executable path, so a Perch the developer has open is neither
    # mistaken for the test launch nor quit by it.
    if pgrep -f "$TEST_BINARY" >/dev/null; then
        printf '  ok   app launches and stays running\n'
    else
        printf '  FAIL app launched then exited\n'
        FAILED=1
    fi
else
    printf '  FAIL open(1) refused the bundle\n'
    FAILED=1
fi

if [ "$FAILED" -ne 0 ]; then
    printf '\nbundle checks FAILED\n'
    exit 1
fi
printf '\nall bundle checks passed\n'
