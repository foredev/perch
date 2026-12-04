#!/bin/bash
# Writes Resources/Acknowledgements.txt: Perch's license, then the license and NOTICE
# files of every package in Package.resolved (including licenses of code vendored under
# a package's Sources), then the third-party files under Resources/ThirdParty. The
# licenses require these texts to ship with the app; the About window shows them.
#
# swift-nio-ssl vendors BoringSSL but only links to its license, so the license is kept
# in Resources/ThirdParty for the revision named in BoringSSL-REVISION. When an update
# vendors a new revision this script stops and says how to fetch the matching license.
#
# Run it after changing dependencies. With --check it only reports whether the committed
# file is current, which the bundle test uses.
set -euo pipefail

cd "$(dirname "$0")/.."
OUT="Resources/Acknowledgements.txt"

CHECK=false
case "${1:-}" in
    "") ;;
    --check) CHECK=true ;;
    *) printf 'usage: %s [--check]\n' "$0" >&2; exit 2 ;;
esac

[ -d .build/checkouts ] || swift package resolve >/dev/null

RULE='--------------------------------------------------------------------------------'

section() {
    local name="$1" detail="$2"
    printf '\n%s\n%s\n%s\n%s\n\n' "$RULE" "$name" "$detail" "$RULE"
}

generate() {
    printf 'Perch\nhttps://github.com/foredev/perch\n\n'
    printf 'Perch is free and open source software, released under the Apache License 2.0.\n'
    printf 'It includes the open source software listed below, under their own licenses.\n'

    section "Perch" "Apache License 2.0"
    cat LICENSE

    # identity<TAB>location<TAB>version, sorted by identity for a stable file.
    plutil -convert json -o - Package.resolved \
        | /usr/bin/python3 -I -c '
import json, sys
for pin in sorted(json.load(sys.stdin)["pins"], key=lambda p: p["identity"]):
    print(pin["identity"], pin["location"], pin["state"].get("version", pin["state"].get("revision", "")), sep="\t")
' | while IFS=$'\t' read -r identity location version; do
        local checkout=".build/checkouts/$(basename "$location" .git)"
        [ -d "$checkout" ] || { printf 'error: no checkout for %s at %s\n' "$identity" "$checkout" >&2; exit 1; }
        section "$identity $version" "${location%.git}"
        local found=false
        for file in "$checkout"/LICENSE* "$checkout"/NOTICE*; do
            [ -f "$file" ] || continue
            [ "$found" = true ] && printf '\n'
            cat "$file"
            found=true
        done
        $found || { printf 'error: %s has no LICENSE file\n' "$identity" >&2; exit 1; }
        while IFS= read -r file; do
            printf '\n%s\n\n' "${file#"$checkout"/}"
            cat "$file"
        done < <(find "$checkout/Sources" -iname 'LICENSE*' -type f | sort)
    done

    local vendored=".build/checkouts/swift-nio-ssl/Sources/CNIOBoringSSL/hash.txt"
    local revision
    revision="$(cat Resources/ThirdParty/BoringSSL-REVISION)"
    if ! grep -q "$revision" "$vendored"; then
        printf 'error: swift-nio-ssl vendors a new BoringSSL revision (%s).\n' "$vendored" >&2
        printf 'Fetch its LICENSE into Resources/ThirdParty/BoringSSL-LICENSE.txt from\n' >&2
        printf 'https://boringssl.googlesource.com/boringssl/+/<revision>/LICENSE and update BoringSSL-REVISION.\n' >&2
        exit 1
    fi
    section "BoringSSL (vendored in swift-nio-ssl)" "https://boringssl.googlesource.com/boringssl at $revision"
    cat Resources/ThirdParty/BoringSSL-LICENSE.txt

    section "Octicons (the GitHub mark)" "https://github.com/primer/octicons"
    cat Resources/ThirdParty/Octicons-LICENSE.txt
}

if $CHECK; then
    if generate | cmp -s - "$OUT"; then
        exit 0
    fi
    printf '%s is out of date; run scripts/acknowledgements.sh\n' "$OUT" >&2
    exit 1
fi

generate > "$OUT"
printf 'Wrote %s (%s)\n' "$OUT" "$(du -h "$OUT" | cut -f1 | tr -d ' ')"
