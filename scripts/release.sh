#!/bin/bash
# Builds dist/Perch.pkg for the Mac App Store: the store variant of the app from
# build-app.sh (PERCH_VARIANT=store, bundle ID dev.fore.perch), re-signed with
# an Apple Distribution certificate and the store provisioning profile, wrapped in a
# signed installer package, then validated by App Store Connect.
#
#   release.sh                validate only; uploads nothing and changes nothing on GitHub
#   release.sh --upload       also upload, then tag HEAD as v<version> and create or update
#                             the draft GitHub Release for it
#   release.sh --record-only  only the tag and draft release step, for when it failed after
#                             an upload; builds and uploads nothing, and only works on the
#                             commit this machine last uploaded
#
# Needs, once per machine, in release.env at the repo root (git ignores it; copy
# release.env.example) or in the environment (see docs/app-store/releasing.md):
#   PERCH_PROFILE        path to the Mac App Store provisioning profile for dev.fore.perch
#   PERCH_ASC_KEY_ID     App Store Connect API key ID; AuthKey_<id>.p8 in
#                        ~/.appstoreconnect/private_keys
#   PERCH_ASC_ISSUER_ID  the API key's issuer ID
# Optional:
#   PERCH_BUILD_NUMBER CFBundleVersion; defaults to the commit count on HEAD. Not allowed
#                      with --upload or --record-only, where the build number must be the
#                      commit count so a tag and its build always match.
#   PERCH_APP_IDENTITY / PERCH_INSTALLER_IDENTITY  certificate names, when the defaults
#                      match more than one certificate
set -euo pipefail

cd "$(dirname "$0")/.."

usage() { printf 'usage: %s [--upload | --record-only]\n' "$0" >&2; exit 2; }
[ $# -le 1 ] || usage
case "${1:-}" in
    "") MODE=validate ;;
    --upload) MODE=upload ;;
    --record-only) MODE=record ;;
    *) usage ;;
esac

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
BUNDLE_NAME="Perch"
APP="dist/Perch.app"
PKG="dist/Perch.pkg"
APP_IDENTITY="${PERCH_APP_IDENTITY:-Apple Distribution}"
INSTALLER_IDENTITY="${PERCH_INSTALLER_IDENTITY:-3rd Party Mac Developer Installer}"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || fail "CFBundleShortVersionString '$VERSION' is not a version like 1.2.3"
TAG="v$VERSION"

# Releases: every upload is tied to a tag v<version> on the commit it was built from and
# to a draft GitHub Release, which is published by hand once Apple approves the version.
# origin is the source of truth, so these checks ask it rather than local refs.

REPO=""               # owner/name on GitHub
HEAD_COMMIT=""
RELEASE_ID=""         # the draft release for TAG, if there is one
REMOTE_TAG_OBJECT=""  # what refs/tags/TAG on origin points at (the annotated tag object)
REMOTE_TAG_COMMIT=""  # the commit it points at in the end

# The last successful upload from this machine, as "<version> <build> <commit>". It lives
# in the git directory, out of the working tree and safe from make clean, so
# --record-only can check that it records a build App Store Connect really has.
LAST_UPLOAD_FILE="$(git rev-parse --git-path perch-last-upload)"
LAST_UPLOAD=""
[ ! -f "$LAST_UPLOAD_FILE" ] || LAST_UPLOAD="$(<"$LAST_UPLOAD_FILE")"

# The owner/name of origin on GitHub, from the path of its URL. Taking the path rather
# than handing gh the whole URL keeps SSH host aliases such as git@github-work:o/r working.
origin_repo() {
    local url path
    url="$(git remote get-url origin)" || return 1
    path="${url%/}"
    path="${path%.git}"
    path="${path##*:}"
    [[ "$path" =~ ([^/]+/[^/]+)$ ]] || return 1
    printf '%s\n' "${BASH_REMATCH[1]}"
}

# Refuses to release unless HEAD is a clean, pushed commit on main and the version has
# not been released yet. Fills in the variables above.
check_release_state() {
    [ -z "${PERCH_BUILD_NUMBER:-}" ] \
        || fail "unset PERCH_BUILD_NUMBER (environment or release.env): a release's build number is always the commit count, so the tag and the build match"

    command -v gh >/dev/null || fail "the GitHub CLI is needed to record releases; brew install gh"
    # Only the account gh uses for github.com: plain gh auth status also fails when some
    # other host or account has a problem.
    gh auth status --active --hostname github.com >/dev/null 2>&1 \
        || fail "gh is not signed in to github.com; run: gh auth status --hostname github.com"

    # Untracked files count, whatever status.showUntrackedFiles says: SwiftPM builds every
    # file under Sources. Ignored files such as release.env and dist/ do not.
    local dirty
    dirty="$(git status --porcelain --untracked-files=normal)"
    [ -z "$dirty" ] || fail "the working tree has uncommitted changes; a release must be built from a commit on main:
$dirty"

    git fetch --quiet --no-tags origin '+refs/heads/main:refs/remotes/origin/main' \
        || fail "could not fetch main from origin; check the network and try again"
    HEAD_COMMIT="$(git rev-parse HEAD)"
    local main branch
    main="$(git rev-parse refs/remotes/origin/main)"
    branch="$(git symbolic-ref --quiet --short HEAD || printf 'a detached HEAD')"
    if [ "$MODE" = upload ] && [ "$HEAD_COMMIT" != "$main" ]; then
        local counts
        counts="$(git rev-list --left-right --count "HEAD...$main")"
        fail "HEAD ($branch) is not the tip of origin/main: ${counts%%[[:space:]]*} commit(s) ahead, ${counts##*[[:space:]]} behind. Upload from an up-to-date main: git switch main && git pull"
    fi
    # Recording comes after an upload, and main may have moved on since, so the uploaded
    # commit need not be the tip. Which commit that is gets checked below.
    if [ "$MODE" = record ] && ! git merge-base --is-ancestor HEAD "$main"; then
        fail "HEAD ($branch) is not on origin/main; check out the commit that was uploaded"
    fi

    local origin_path
    origin_path="$(origin_repo)" || fail "could not tell the GitHub repository from the URL of origin"
    REPO="$(gh repo view "$origin_path" --json nameWithOwner --jq .nameWithOwner)" \
        || fail "could not look up $origin_path on GitHub; check the network and gh auth status"

    # gh release view cannot tell "no release" from a network error, so list them all.
    # Draft releases have no published tag and only show up in this list.
    local releases published drafts
    releases="$(gh api --paginate "repos/$REPO/releases?per_page=100" \
        --jq ".[] | select(.tag_name == \"$TAG\") | \"\(.id) \(.draft)\"")" \
        || fail "could not list the GitHub releases of $REPO"
    published="$(awk '$2 == "false"' <<<"$releases")"
    drafts="$(awk '$2 == "true" { print $1 }' <<<"$releases")"
    [ -z "$published" ] || fail "Perch $VERSION is already released; bump CFBundleShortVersionString in a PR"
    [ "$(grep -c . <<<"$drafts" || true)" -le 1 ] \
        || fail "there is more than one draft release for $TAG on GitHub; delete all but one"
    RELEASE_ID="$drafts"

    local refs
    refs="$(git ls-remote origin "refs/tags/$TAG" "refs/tags/$TAG^{}")" \
        || fail "could not read the tags on origin; check the network and try again"
    REMOTE_TAG_OBJECT="$(awk -v ref="refs/tags/$TAG" '$2 == ref { print $1 }' <<<"$refs")"
    REMOTE_TAG_COMMIT="$(awk -v ref="refs/tags/$TAG^{}" '$2 == ref { print $1 }' <<<"$refs")"
    REMOTE_TAG_COMMIT="${REMOTE_TAG_COMMIT:-$REMOTE_TAG_OBJECT}"

    # HEAD counts as uploaded when the tag marks it (tags are only pushed after an upload)
    # or when this machine recorded uploading it. Its build number is the commit count, so
    # a new upload needs a later commit on main: App Store Connect refuses a build number
    # it has already seen.
    local this_upload="$VERSION $BUILD_NUMBER $HEAD_COMMIT" uploaded=false
    if [ "$REMOTE_TAG_COMMIT" = "$HEAD_COMMIT" ] || [ "$LAST_UPLOAD" = "$this_upload" ]; then
        uploaded=true
    fi
    if [ "$MODE" = upload ] && $uploaded; then
        local missing="" message
        if [ "$REMOTE_TAG_COMMIT" != "$HEAD_COMMIT" ]; then
            missing="the missing tag and draft release"
        elif [ -z "$RELEASE_ID" ]; then
            missing="the missing draft release"
        fi
        message="this commit is already uploaded as Perch $VERSION ($BUILD_NUMBER), and App Store Connect will not accept build $BUILD_NUMBER again."
        [ -z "$missing" ] || message+=" To add $missing without uploading, run: make release-record."
        fail "$message To upload again, merge a new commit to main through a PR and upload that"
    fi
    if [ "$MODE" = record ] && ! $uploaded; then
        # Recording any other commit would tag and draft a build Apple never got, and
        # then block the real upload of that commit.
        if [ -n "$LAST_UPLOAD" ]; then
            local up_version up_build up_commit
            read -r up_version up_build up_commit <<<"$LAST_UPLOAD"
            fail "the last upload from this machine is Perch $up_version ($up_build) from commit ${up_commit:0:12}, not HEAD ($VERSION, build $BUILD_NUMBER, ${HEAD_COMMIT:0:12}). Check that commit out and run this again: git switch --detach $up_commit"
        fi
        fail "there is no record of uploading HEAD (${HEAD_COMMIT:0:12}): this machine did not upload it and $TAG on origin does not mark it. --record-only only records a build that was uploaded"
    fi

    if [ -n "$REMOTE_TAG_COMMIT" ] && [ "$REMOTE_TAG_COMMIT" != "$HEAD_COMMIT" ]; then
        # The tag marks an earlier upload of this version; this one must be built from a
        # later commit, so its build number is higher.
        git merge-base --is-ancestor "$REMOTE_TAG_COMMIT" HEAD 2>/dev/null \
            || fail "$TAG on origin points at $REMOTE_TAG_COMMIT, which is not an earlier commit of HEAD, so this build number may not be higher than the one uploaded. Find out why before releasing"
        printf 'Perch %s has a draft or no GitHub Release yet; %s will move from %s to %s.\n' \
            "$VERSION" "$TAG" "${REMOTE_TAG_COMMIT:0:12}" "${HEAD_COMMIT:0:12}"
    fi

    local local_tag
    local_tag="$(git rev-parse --quiet --verify "refs/tags/$TAG^{commit}" || true)"
    if [ -n "$local_tag" ] && [ "$local_tag" != "$REMOTE_TAG_COMMIT" ]; then
        printf 'note: your local tag %s (%s) differs from origin; it will be replaced.\n' "$TAG" "${local_tag:0:12}"
    fi
}

# What to run when recording on GitHub fails, so a failure after a successful upload is
# never silent and never needs another upload.
record_fail() {
    printf '\nerror: %s\n' "$1" >&2
    if [ "$MODE" = upload ]; then
        printf 'The upload of Perch %s (%s) succeeded; only the tag and draft release are missing.\n' \
            "$VERSION" "$BUILD_NUMBER" >&2
    fi
    printf 'Fix the cause, then redo just this step, without uploading, on the uploaded commit (main may move on in the meantime):\n  git switch --detach %s\n  make release-record   (or: scripts/release.sh --record-only)\n' \
        "$HEAD_COMMIT" >&2
    exit 1
}

# Tags HEAD as v<version> on origin, moving the tag if an earlier upload of this version
# had it, and creates or updates the version's draft GitHub Release.
record_release() {
    if [ "$REMOTE_TAG_COMMIT" = "$HEAD_COMMIT" ]; then
        printf 'Tag %s on origin already marks this commit.\n' "$TAG"
        git fetch --quiet --no-tags origin "+refs/tags/$TAG:refs/tags/$TAG" || true
    else
        git tag --force --annotate "$TAG" --message "Perch $VERSION, App Store build $BUILD_NUMBER" "$HEAD_COMMIT" >/dev/null \
            || record_fail "could not create the tag $TAG"
        if [ -n "$REMOTE_TAG_OBJECT" ]; then
            # Move the tag, but only from where it was when checked, so a tag someone
            # else moved in the meantime is not overwritten.
            printf 'Moving tag %s on origin to %s...\n' "$TAG" "${HEAD_COMMIT:0:12}"
            git push --quiet --force-with-lease="refs/tags/$TAG:$REMOTE_TAG_OBJECT" origin "refs/tags/$TAG" \
                || record_fail "could not move the tag $TAG on origin (only repository admins may change v* tags)"
        else
            printf 'Pushing tag %s...\n' "$TAG"
            git push --quiet origin "refs/tags/$TAG" \
                || record_fail "could not push the tag $TAG to origin (only repository admins may create v* tags)"
        fi
    fi

    local notes body url method endpoint action
    notes="$(gh api --method POST "repos/$REPO/releases/generate-notes" \
        -f tag_name="$TAG" -f target_commitish="$HEAD_COMMIT" --jq .body)" \
        || record_fail "could not generate release notes for $TAG on GitHub"
    body="$(printf 'App Store build %s, from commit %s.\n\n%s' "$BUILD_NUMBER" "$HEAD_COMMIT" "$notes")"
    if [ -n "$RELEASE_ID" ]; then
        method=PATCH endpoint="repos/$REPO/releases/$RELEASE_ID" action=update
    else
        method=POST endpoint="repos/$REPO/releases" action=create
    fi
    printf 'Saving the draft release for %s...\n' "$TAG"
    url="$(gh api --method "$method" "$endpoint" \
        -f tag_name="$TAG" -f target_commitish="$HEAD_COMMIT" -f name="Perch $VERSION" \
        -f body="$body" -F draft=true --jq .html_url)" \
        || record_fail "could not $action the draft release for $TAG on GitHub"
    printf '\nDraft release: %s\nPublish it by hand once Apple approves Perch %s. Until then, a new upload of %s moves the tag.\n' \
        "$url" "$VERSION" "$VERSION"
}

if [ "$MODE" = validate ]; then
    BUILD_NUMBER="${PERCH_BUILD_NUMBER:-$(git rev-list --count HEAD)}"
else
    BUILD_NUMBER="$(git rev-list --count HEAD)"
fi
[[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || fail "build number '$BUILD_NUMBER' is not a whole number"

if [ "$MODE" = record ]; then
    check_release_state
    printf 'Recording the upload of Perch %s (%s) from commit %s.\n' \
        "$VERSION" "$BUILD_NUMBER" "${HEAD_COMMIT:0:12}"
    record_release
    exit 0
fi

# Preflight: check everything before spending a release build on it.

# Only the store variant of the bundle may reach the store. A dev build has its own bundle
# ID, name and icon and no container migration, so uploading one would be a different app.
case "${PERCH_VARIANT:-store}" in
    store) ;;
    *) fail "PERCH_VARIANT is '$PERCH_VARIANT', but a release is always the store variant; unset it (environment or release.env)" ;;
esac

[ "$MODE" != upload ] || check_release_state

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

# An upload already refused a dirty tree above; a validation build only warns.
if [ "$MODE" = validate ] && ! git diff --quiet HEAD -- 2>/dev/null; then
    printf 'warning: the working tree has uncommitted changes; this build will include them\n' >&2
fi

# Build, then replace the ad-hoc signature with the store one.

PERCH_VARIANT=store ./scripts/build-app.sh

# Check the bundle really is the store build before signing anything for the store.
built_value() { plutil -extract "$1" raw "$APP/Contents/Info.plist" 2>/dev/null || true; }
BUILT_ID="$(built_value CFBundleIdentifier)"
[ "$BUILT_ID" = "$BUNDLE_ID" ] \
    || fail "the bundle's CFBundleIdentifier is '$BUILT_ID', not $BUNDLE_ID; build-app.sh did not build the store variant"
BUILT_NAME="$(built_value CFBundleName)"
[ "$BUILT_NAME" = "$BUNDLE_NAME" ] \
    || fail "the bundle's CFBundleName is '$BUILT_NAME', not $BUNDLE_NAME; build-app.sh did not build the store variant"
[ -s "$APP/Contents/Resources/container-migration.plist" ] \
    || fail "the bundle has no container-migration.plist, so the store build would not carry existing users' brokers into the sandbox"

printf '\nPreparing %s %s (%s) for the App Store, team %s...\n' "$APP" "$VERSION" "$BUILD_NUMBER" "$TEAM_ID"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
[ -s "$APP/Contents/Resources/Assets.car" ] \
    || fail "the bundle has no Assets.car; the App Store requires one (install Xcode for actool)"

# A downloaded profile carries com.apple.quarantine, and cp keeps it. App Store Connect
# refuses any file in the package with that attribute (ITMS-91109), so strip them all.
xattr -cr "$APP"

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
if xattr -lr "$APP" | grep -q com.apple.quarantine; then
    fail "a file in $APP still carries com.apple.quarantine"
fi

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

if [ "$MODE" = upload ]; then
    printf 'Uploading...\n'
    xcrun altool --upload-app -f "$PKG" -t macos --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"
    printf '%s %s %s\n' "$VERSION" "$BUILD_NUMBER" "$HEAD_COMMIT" > "$LAST_UPLOAD_FILE" \
        || printf 'warning: could not write %s; if recording fails, make release-record will not know this upload\n' "$LAST_UPLOAD_FILE" >&2
    printf '\nUploaded Perch %s (%s). It shows up in App Store Connect after processing.\n\n' "$VERSION" "$BUILD_NUMBER"
    record_release
else
    printf '\nBuilt and validated %s: Perch %s (%s). Upload it with: make release-upload\n' "$PKG" "$VERSION" "$BUILD_NUMBER"
fi
