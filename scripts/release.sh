#!/bin/bash
# Builds dist/Perch.pkg for the Mac App Store: the app from build-app.sh, re-signed with
# an Apple Distribution certificate and the store provisioning profile, wrapped in a
# signed installer package, then validated by App Store Connect. Uploads with --upload.
#
# Needs, once per machine, in release.env at the repo root (git ignores it; copy
# release.env.example) or in the environment (see docs/app-store/releasing.md):
#   PERCH_PROFILE        path to the Mac App Store provisioning profile for dev.fore.perch
#   PERCH_ASC_KEY_ID     App Store Connect API key ID; AuthKey_<id>.p8 in
#                        ~/.appstoreconnect/private_keys
#   PERCH_ASC_ISSUER_ID  the API key's issuer ID
# Optional:
#   PERCH_BUILD_NUMBER CFBundleVersion; defaults to the commit count on HEAD
#   PERCH_APP_IDENTITY / PERCH_INSTALLER_IDENTITY  certificate names, when the defaults
#                      match more than one certificate
set -euo pipefail

cd "$(dirname "$0")/.."

UPLOAD=false
for arg in "$@"; do
    case "$arg" in
        --upload) UPLOAD=true ;;
        *) printf 'usage: %s [--upload]\n' "$0" >&2; exit 2 ;;
    esac
done

fail() { printf 'error: %s\n' "$*" >&2; exit 1; }

# Settings for this repo only, so they stay out of the shell profile shared with
# other projects. The environment wins over the file.
if [ -f release.env ]; then
    env_profile="${PERCH_PROFILE:-}" env_key="${PERCH_ASC_KEY_ID:-}" env_issuer="${PERCH_ASC_ISSUER_ID:-}"
    # shellcheck source=/dev/null
    source release.env
    PERCH_PROFILE="${env_profile:-${PERCH_PROFILE:-}}"
    PERCH_ASC_KEY_ID="${env_key:-${PERCH_ASC_KEY_ID:-}}"
    PERCH_ASC_ISSUER_ID="${env_issuer:-${PERCH_ASC_ISSUER_ID:-}}"
fi

BUNDLE_ID="dev.fore.perch"
APP="dist/Perch.app"
PKG="dist/Perch.pkg"
APP_IDENTITY="${PERCH_APP_IDENTITY:-Apple Distribution}"
INSTALLER_IDENTITY="${PERCH_INSTALLER_IDENTITY:-3rd Party Mac Developer Installer}"

# Preflight: check everything before spending a release build on it.

PROFILE="${PERCH_PROFILE:-}"
[ -n "$PROFILE" ] || fail "set PERCH_PROFILE in release.env to the Mac App Store provisioning profile"
PROFILE="${PROFILE/#\~/$HOME}"
[ -f "$PROFILE" ] || fail "no provisioning profile at $PROFILE"
ASC_KEY_ID="${PERCH_ASC_KEY_ID:-}"
ASC_ISSUER_ID="${PERCH_ASC_ISSUER_ID:-}"
[ -n "$ASC_KEY_ID" ] || fail "set PERCH_ASC_KEY_ID in release.env to the App Store Connect API key ID"
[ -n "$ASC_ISSUER_ID" ] || fail "set PERCH_ASC_ISSUER_ID in release.env to the API key's issuer ID"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

security cms -D -i "$PROFILE" > "$WORK/profile.plist" 2>/dev/null \
    || fail "$PROFILE is not a provisioning profile"
profile_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$WORK/profile.plist" 2>/dev/null; }

TEAM_ID="$(profile_value 'TeamIdentifier:0')" || fail "the profile has no team identifier"
PROFILE_APP_ID="$(profile_value 'Entitlements:com.apple.application-identifier')" \
    || fail "the profile has no application identifier; is it a macOS profile?"
[ "$PROFILE_APP_ID" = "$TEAM_ID.$BUNDLE_ID" ] \
    || fail "the profile is for $PROFILE_APP_ID, not $TEAM_ID.$BUNDLE_ID"
if profile_value 'ProvisionedDevices' >/dev/null || profile_value 'ProvisionsAllDevices' >/dev/null; then
    fail "the profile is a development or Developer ID profile; create a Mac App Store one"
fi
EXPIRY="$(plutil -extract ExpirationDate raw -o - "$WORK/profile.plist")" \
    || fail "the profile has no expiration date"
EXPIRY_EPOCH="$(TZ=UTC date -j -f '%Y-%m-%dT%H:%M:%SZ' "$EXPIRY" +%s)" \
    || fail "could not read the profile's expiration date '$EXPIRY'"
[ "$EXPIRY_EPOCH" -gt "$(date +%s)" ] || fail "the profile expired on $EXPIRY"

# Each identity must match exactly one certificate in the keychain, or codesign and
# productbuild would refuse or pick one arbitrarily.
check_identity() {
    local name="$1" policy="$2" count
    count="$(security find-identity -v -p "$policy" | grep -cF "\"$name" || true)"
    case "$count" in
        1) ;;
        0) fail "no valid '$name' certificate in the keychain" ;;
        *) fail "$count certificates match '$name'; set the full name in the matching PERCH_*_IDENTITY" ;;
    esac
}
check_identity "$APP_IDENTITY" codesigning
check_identity "$INSTALLER_IDENTITY" basic

KEY_FILE="AuthKey_$ASC_KEY_ID.p8"
KEY_FOUND=false
for dir in ./private_keys ~/private_keys ~/.private_keys ~/.appstoreconnect/private_keys "${API_PRIVATE_KEYS_DIR:-}"; do
    if [ -n "$dir" ] && [ -f "$dir/$KEY_FILE" ]; then KEY_FOUND=true; fi
done
$KEY_FOUND || fail "$KEY_FILE not found; put it in ~/.appstoreconnect/private_keys"

if ! git diff --quiet HEAD -- 2>/dev/null; then
    printf 'warning: the working tree has uncommitted changes; this build will include them\n' >&2
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
BUILD_NUMBER="${PERCH_BUILD_NUMBER:-$(git rev-list --count HEAD)}"
[[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || fail "build number '$BUILD_NUMBER' is not a whole number"

# Build, then replace the ad-hoc signature with the store one.

./scripts/build-app.sh

printf '\nPreparing %s %s (%s) for the App Store, team %s...\n' "$APP" "$VERSION" "$BUILD_NUMBER" "$TEAM_ID"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"

# The store build carries the team's identity on top of the sandbox entitlements. These
# two keys are generated rather than committed: they need the team ID, and an ad-hoc
# build carrying them would not launch.
ENTITLEMENTS="$WORK/Perch.entitlements"
cp Resources/Perch.entitlements "$ENTITLEMENTS"
/usr/libexec/PlistBuddy \
    -c "Add :com.apple.application-identifier string $TEAM_ID.$BUNDLE_ID" \
    -c "Add :com.apple.developer.team-identifier string $TEAM_ID" \
    "$ENTITLEMENTS" >/dev/null

codesign --force --sign "$APP_IDENTITY" \
    --entitlements "$ENTITLEMENTS" \
    --options runtime \
    --timestamp=none \
    "$APP"
codesign --verify --deep --strict "$APP"

codesign -d --entitlements - --xml "$APP" > "$WORK/signed.plist" 2>/dev/null
SIGNED_APP_ID="$(/usr/libexec/PlistBuddy -c 'Print :com.apple.application-identifier' "$WORK/signed.plist" 2>/dev/null || true)"
[ "$SIGNED_APP_ID" = "$TEAM_ID.$BUNDLE_ID" ] \
    || fail "the signed app carries application identifier '$SIGNED_APP_ID'"

printf 'Packaging %s...\n' "$PKG"
rm -f "$PKG"
productbuild --component "$APP" /Applications --sign "$INSTALLER_IDENTITY" "$PKG"
pkgutil --check-signature "$PKG" >/dev/null || fail "$PKG is not signed"

printf 'Validating with App Store Connect...\n'
xcrun altool --validate-app -f "$PKG" -t macos --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"

if $UPLOAD; then
    printf 'Uploading...\n'
    xcrun altool --upload-app -f "$PKG" -t macos --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"
    printf '\nUploaded Perch %s (%s). It shows up in App Store Connect after processing.\n' "$VERSION" "$BUILD_NUMBER"
else
    printf '\nBuilt and validated %s: Perch %s (%s). Upload it with: make release-upload\n' "$PKG" "$VERSION" "$BUILD_NUMBER"
fi
