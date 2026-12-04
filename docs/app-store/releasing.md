# Releasing to the Mac App Store

`make release` builds `dist/Perch.pkg`, signs it for the store and has App Store Connect
validate it. `make release-upload` does the same and then uploads it. Perch ships for
Apple silicon only.

## One-time setup

On developer.apple.com, under Certificates, Identifiers & Profiles:

1. Create an **Apple Distribution** certificate and a **Mac Installer Distribution**
   certificate, and install both in your login keychain. The installer certificate shows
   up in Keychain Access as "3rd Party Mac Developer Installer".
2. Create a **Mac App Store Connect** provisioning profile for the App ID
   `dev.fore.perch`, using the Apple Distribution certificate, and download it.

In App Store Connect, under Users and Access, Integrations, Team Keys:

3. Create an API key with the App Manager role. Download `AuthKey_<KEY ID>.p8` (it can
   only be downloaded once) into `~/.appstoreconnect/private_keys/`.

Then copy `release.env.example` to `release.env` at the repo root and fill it in. Git
ignores `release.env`, and keeping the settings there rather than in your shell profile
keeps them away from other projects. Variables set in the environment override the file.

```bash
PERCH_PROFILE=~/Certificates/Perch_Mac_App_Store.provisionprofile
PERCH_ASC_KEY_ID=<key ID>
PERCH_ASC_ISSUER_ID=<issuer ID shown above the key list>
```

Never commit the profile, the key or `release.env`. `.gitignore` excludes all three.

## Each release

1. Set `CFBundleShortVersionString` in `Resources/Info.plist` if the version changes.
2. Run `make release` on a clean checkout of `main`. The script checks the profile, both
   certificates and the API key before building, so a missing piece fails in seconds.
3. Run `make release-upload`, then pick the build in App Store Connect once it has been
   processed.

The build number (`CFBundleVersion`) defaults to the commit count on `HEAD`, so every
release from a newer `main` gets a higher number, as App Store Connect requires. Set
`PERCH_BUILD_NUMBER` to upload the same commit twice.

If more than one certificate matches "Apple Distribution" or "3rd Party Mac Developer
Installer", set `PERCH_APP_IDENTITY` or `PERCH_INSTALLER_IDENTITY` to the full name
from `security find-identity -v`.

## What the store build adds

The store build is `make app` with three changes:

- It is signed with the Apple Distribution certificate instead of ad hoc.
- It carries the provisioning profile as `Contents/embedded.provisionprofile`.
- Its entitlements gain `com.apple.application-identifier` and
  `com.apple.developer.team-identifier`. The script reads the team ID from the profile
  and adds these at build time, because a local build carrying them would not launch.

Saved passwords are kept when someone moves from a local build to the store build, but
macOS may ask once to allow Perch access to them, because the signer changed.
