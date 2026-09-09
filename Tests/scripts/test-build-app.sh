#!/bin/bash
# Verifies scripts/build-app.sh produces a launchable, signed bundle.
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

printf 'Building Perch.app...\n'
./scripts/build-app.sh >/dev/null

APP="dist/Perch.app"
printf 'Checking bundle:\n'
check "executable exists"            "[ -x '$APP/Contents/MacOS/Perch' ]"
check "executable is arm64"          "lipo -archs '$APP/Contents/MacOS/Perch' | grep arm64"
check "Info.plist is valid"          "plutil -lint '$APP/Contents/Info.plist'"
check "bundle id is dev.fore.Perch"  "[ \"\$(plutil -extract CFBundleIdentifier raw '$APP/Contents/Info.plist')\" = 'dev.fore.Perch' ]"
check "minimum system is 15.0"       "[ \"\$(plutil -extract LSMinimumSystemVersion raw '$APP/Contents/Info.plist')\" = '15.0' ]"
check "code signature verifies"      "codesign --verify --deep --strict '$APP'"
check "hardened runtime enabled"     "codesign -d --verbose=4 '$APP' 2>&1 | grep 'flags=.*runtime'"
check "no secrets in bundle"         "! grep -rl 'hunter2' '$APP'"
check "no restricted entitlements"   "! codesign -d --entitlements - '$APP' 2>&1 | grep keychain-access-groups"
check "icon is in the bundle"        "[ -s '$APP/Contents/Resources/Perch.icns' ]"
check "Info.plist names the icon"    "[ \"\$(plutil -extract CFBundleIconFile raw '$APP/Contents/Info.plist')\" = 'Perch' ]"

# A bundle can sign cleanly and still be refused by launchd, so actually launch it.
printf 'Launching bundle:\n'
if open "$APP"; then
    sleep 3
    if pgrep -x Perch >/dev/null; then
        printf '  ok   app launches and stays running\n'
        osascript -e 'tell application "Perch" to quit' >/dev/null 2>&1 || pkill -x Perch || true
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
