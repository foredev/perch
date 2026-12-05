# Developing Perch

Details for people building and changing Perch. For using it, see the
[README](../README.md).

## Code layout

| Path | Purpose |
|---|---|
| `Sources/PerchCore` | All logic — models, connections, persistence, secrets, layout state. No UI, no AppKit. |
| `Sources/Perch` | SwiftUI app shell. Deliberately thin. |
| `Tests/PerchCoreTests` | Unit tests, runnable with `swift test` on a bare machine. |
| `Tests/scripts` | Shell tests for the bundle. |
| `scripts/build-app.sh` | Assembles and signs `dist/Perch.app`, as Perch Dev or as the store build. |
| `scripts/icon/` | Draws the app icon; `make icon` regenerates `Resources/Perch.icns` and `Resources/PerchDev.icns`. `compile-catalog.sh` compiles an icns into the bundle's `Assets.car`. |
| `scripts/ui/` | Tools to drive and measure the running app; see its README. |

Logic lives in `PerchCore` so behaviour is verifiable from the terminal without
driving the GUI. Pane collapse/restore, for instance, is plain testable model
code rather than view state.

The design is in [`plans/2026-09-09-perch-design.md`](plans/2026-09-09-perch-design.md),
and each milestone's plan is next to it.

## Two identities

Perch has two identities, so the App Store version and a build of your own can be
installed on the same Mac without sharing brokers, passwords or settings.
`scripts/build-app.sh` picks one with `PERCH_VARIANT`:

| `PERCH_VARIANT` | App | Bundle ID | Built by |
|---|---|---|---|
| `dev` (default) | Perch Dev, icon with a DEV badge | `dev.fore.perch.dev` | `make app`, `make bundle-test` |
| `store` | Perch | `dev.fore.perch` | `make release` |

Both are written to `dist/Perch.app`. `Resources/Info.plist` holds the store values; a dev
build rewrites the bundle ID and name in its own copy. Only the store build carries
`container-migration.plist`, which moves an old unsandboxed
`~/Library/Application Support/Perch` into the container on first launch (see
[Where data lives](#where-data-lives)). So opening a dev build never empties the
folder `make run` uses.

`make bundle-test` launches a copy of the dev bundle under the bundle ID
`dev.fore.perch.bundletest`, so it gets its own empty container and leaves both your
Perch Dev and your App Store Perch alone.

A build of your own is ad-hoc signed unless you set `PERCH_SIGN_IDENTITY` (see
[Keychain prompts on every build](#keychain-prompts-on-every-build)). That is enough for
your own machines. Perch reaches other people through the Mac App Store, which signs
the App Store version, so it does not need a Developer ID or notarization. Both
identities are sandboxed (`Resources/Perch.entitlements`), as the Mac App Store requires.

Maintainers build the Mac App Store package with `make release`. See
[app-store/releasing.md](app-store/releasing.md).

## Keychain prompts on every build

macOS may ask permission for Perch to read a broker password from the Keychain, and
with an ad-hoc signature it asks again after every rebuild. That is not Perch losing
the password — it is macOS correctly noticing that the application asking is not
byte-for-byte the one you granted access to. An ad-hoc signature has no stable
identity: change anything in the bundle and its code hash changes.

Two ways to stop it:

**Give Perch a stable identity.** Create a self-signed code-signing certificate once —
Keychain Access → Certificate Assistant → Create a Certificate, name it e.g.
`Perch Local`, Identity Type *Self Signed Root*, Certificate Type *Code Signing* —
then build with it:

```bash
PERCH_SIGN_IDENTITY="Perch Local" make app
```

The certificate never has to be trusted by Apple; it only has to stay the same, so
"Always Allow" keeps applying across rebuilds.

**Or store no password.** A profile with no username never reads the Keychain at all,
so an anonymous broker such as a local Mosquitto prompts for nothing.

## Where data lives

The App Store Perch and Perch Dev share nothing. `make run` shares only the dev Keychain
service with Perch Dev.

| What | Perch (App Store, `dev.fore.perch`) | Perch Dev (`make app`, `dev.fore.perch.dev`) | `make run` (unbundled) |
|---|---|---|---|
| Broker profiles | `~/Library/Containers/dev.fore.perch/Data/Library/Application Support/Perch/profiles.json` | `~/Library/Containers/dev.fore.perch.dev/Data/Library/Application Support/Perch/profiles.json` | `~/Library/Application Support/Perch/profiles.json` |
| Passwords, key passphrases | Keychain, service `dev.fore.Perch` | Keychain, service `dev.fore.Perch.dev` | Keychain, service `dev.fore.Perch.dev` |
| Window layout | `UserDefaults` under `dev.fore.perch`, key `layout.v2` | `UserDefaults` under `dev.fore.perch.dev`, key `layout.v2` | `UserDefaults` of the `Perch` executable, key `layout.v2` |

The two apps are sandboxed, so their files live inside their own containers. `make run`
is not sandboxed and uses `~/Library/Application Support/Perch` directly. Perch Dev and
`make run` share `dev.fore.Perch.dev`, so a password saved in one is there in the other,
though macOS asks separately for each, because they are different programs.

The Keychain service is chosen from the bundle ID when Perch starts: only the App Store
bundle `dev.fore.perch` uses `dev.fore.Perch`. That name predates the bundle ID, and its
capital P is deliberate: passwords saved by earlier versions live there, and renaming it
would lose them. Every other build, including `make run` and test copies, uses
`dev.fore.Perch.dev`.

Only the App Store build carries a `container-migration.plist`. On its first launch macOS
moves an existing `~/Library/Application Support/Perch` into its container, so someone
upgrading from a pre-sandbox build keeps every broker. Back up `profiles.json` first if
you want a way back: the old build looks in the old folder. Perch Dev never migrates, and
starts with no brokers.

**If you used dev builds before the split.** Until the two identities existed, `make app`
built a sandboxed bundle with the App Store bundle ID. Its brokers are in
`~/Library/Containers/dev.fore.perch`, so they now show up in the App Store version, and
the passwords it saved are under `dev.fore.Perch`, which the App Store version reads too.
Perch Dev starts empty. To give it the same brokers, quit Perch Dev and copy that
`profiles.json` into `~/Library/Containers/dev.fore.perch.dev/Data/Library/Application
Support/Perch/` (launch Perch Dev once first, so the container exists), then enter the
passwords again. Certificate and key files have to be chosen again too, because their
bookmarks only work for the app that made them.

### `profiles.json`

The file is pretty-printed, key-sorted and **contains no secrets**, so it is safe to
read, diff and share. Certificate files are recorded as a path plus a security-scoped
bookmark, an opaque blob that only works for this app on this Mac. A test enforces this
by writing a profile with a stored password and grepping the resulting file for it.

Folders changed the file's top level from a bare array of profiles to
`{ "folders": [...], "profiles": [...] }`. The older shape still loads, and the next save
rewrites it. Profiles carry a `folderID` only once they are filed. Both arrays are
written in the order the sidebar draws them — depth first, folders before profiles.
A build from before folders cannot read the newer file, so downgrading means restoring
a copy of `profiles.json`.

## Testing

`swift test` must pass on a machine with no network and no Docker. The Keychain
test uses a dedicated `dev.fore.Perch.tests` service name, cleans up after
itself, and degrades to a known issue where no Keychain is available.

Integration tests run against a real `eclipse-mosquitto:2` container: connect,
subscribe with granted QoS, publish, MQTT 5, and recovery after a broker
restart. They skip automatically when Docker is absent, and
`PERCH_SKIP_DOCKER_TESTS=1 swift test` skips them deliberately.

## Measured throughput

`make bench` on an M-series Mac, release build:

| Guard | Result |
|---|---|
| Synthetic ingest, single producer | ~875 000 msg/s |
| Synthetic ingest, 8 concurrent producers | ~725 000 msg/s |
| 100 000 messages with the UI coalescer running | ~835 000 msg/s, **5** UI flushes |
| 10 000 messages through a real Mosquitto | all received, 0 dropped inside Perch |
| 50 000 distinct topics | bounded at the node cap |
| 200 000 messages into a 10 000 ring | memory bounded, drops counted |

The third row is the design thesis in one line: ingest cost does not scale with UI
updates. The guards assert a floor well below these figures so they do not fail on
a busy machine, but they will catch a change that makes ingest an order of
magnitude slower.

## The icon

The icon is a perch — the fish, not the verb. `make icon` re-renders every size and
packs `Resources/Perch.icns` from one of two sources, then stamps a DEV badge on every
size for `Resources/PerchDev.icns`, the icon of Perch Dev.
`scripts/icon/build-icns.sh --dev-only` redoes only the badged icon from the existing
`Perch.icns`, without rendering it again. The sources:

| `PERCH_ICON` | Source |
|---|---|
| `faceted` (default) | the artwork in `Resources/icon-source/perch-faceted.png` |
| `drawn` | the Core Graphics drawing in `scripts/icon/make-icon.swift` |

Options: `PERCH_ICON_PLATE=light` swaps the deep-water plate for a pale one,
`PERCH_ICON_FLIP=asis` stops the fish being mirrored, `PERCH_ICON_HALO=plain` drops the
pale outline, and `PERCH_ICON_MARGIN` sets the clear space around the fish in points of
a 1024 icon (default 150 — macOS masks the icon and darkens the plate edges, so artwork
close to the edge reads as cramped even when it is not clipped).

Two details worth knowing if you change the artwork. Its white background is removed by
flooding inwards from the border rather than by keying out white pixels — the fish uses
white as an internal stroke too, and keying punches holes in it. And the pale halo is
not decoration: the artwork's outlines are dark teal, so on the dark plate the dorsal
fin's crest disappeared into the background and read as though the fin had been cut off
flat.
