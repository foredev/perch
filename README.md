# Perch

A native macOS MQTT client: connect to any broker, browse the topic namespace,
inspect payloads and publish test messages. Built to stay responsive with a
firehose pointed at it.

## Status

All eight milestones complete. Perch connects to real brokers over TCP and TLS
speaking MQTT 3.1.1 and 5, applies a profile's subscriptions, publishes,
reconnects on its own after a broker restart or network change, absorbs
messages into a bounded ring buffer and topic tree with per-topic counts and
rates, and shows them in a filterable stream with a JSON-first payload inspector and a
browsable topic tree with per-node counts, rates and retained values. It also
publishes: text, JSON, hex, base64 or a file, with MQTT 5 properties, placeholders,
saved commands and paired replies, and charts a topic's numeric values over time. See
[`docs/plans/2026-09-09-perch-design.md`](docs/plans/2026-09-09-perch-design.md)
for the full design and
[`docs/plans/2026-09-09-perch-milestone-1.md`](docs/plans/2026-09-09-perch-milestone-1.md)
for the current plan.

The icon is a perch — the fish, not the verb. `make icon` re-renders every size and
packs `Resources/Perch.icns` from one of two sources, then stamps a DEV badge on every
size for `Resources/PerchDev.icns`, the icon of Perch Dev (see [Building](#building)).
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

## Requirements

- macOS 15 or later, Apple silicon
- Swift 6.1+ toolchain (Xcode 26 or a matching command-line toolchain)

## Building

```bash
make test          # run the test suite
make bench         # throughput guards, release build, prints the figures
make run           # run from the terminal, unbundled
make app           # build dist/Perch.app as Perch Dev (ad-hoc signed)
make icon          # regenerate the app icons
make acknowledgements  # regenerate the bundled licenses after changing dependencies
make bundle-test   # build the bundle and verify a test copy of it launches
make check         # both test suites
open dist/Perch.app
```

Maintainers build the Mac App Store package with `make release`. See
[docs/app-store/releasing.md](docs/app-store/releasing.md).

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
[Where your data lives](#where-your-data-lives)). So opening a dev build never empties the
folder `make run` uses.

`make bundle-test` launches a copy of the dev bundle under the bundle ID
`dev.fore.perch.bundletest`, so it gets its own empty container and leaves both your
Perch Dev and your App Store Perch alone.

A build of your own is ad-hoc signed unless you set `PERCH_SIGN_IDENTITY` (see
[Keychain prompts on every build](#keychain-prompts-on-every-build)). That is enough for
your own machines. Perch reaches other people through the Mac App Store, which signs
the App Store version, so it does not need a Developer ID or notarization. Both
identities are sandboxed (`Resources/Perch.entitlements`), as the Mac App Store requires.

## Layout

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

## Transports

| Transport | Scheme | Proved against a real broker |
|---|---|---|
| TCP | `mqtt://` | yes |
| TLS | `mqtts://` | yes, with a private CA |
| Mutual TLS | `mqtts://` | yes, and refused without a client certificate |
| WebSocket | `ws://` | yes, messages both ways |
| Secure WebSocket | `wss://` | yes, with a private CA |

MQTT 3.1.1 and MQTT 5 both work on every transport.

For TLS, point the profile at your CA certificate; for mutual TLS add the client
certificate and its unencrypted PEM key. "Allow untrusted certificates" exists for
self-signed brokers and says plainly what it costs.

Perch is sandboxed, so it can only read a certificate or key file you have chosen
with **Choose…** in the broker editor. Choosing it stores a security-scoped bookmark
next to the path, which is what lets Perch read the file again after a relaunch. A path
with no bookmark, which is what brokers saved before the sandbox have, cannot be read
in the sandbox: the editor marks such a file to be chosen again, and connecting says
"Perch needs permission to read ca.pem. Edit the broker and choose the file again."
instead of failing with something vaguer. So after upgrading, each certificate and key
file needs to be chosen once. Builds that are not sandboxed, such as `make run`, fall
back to reading the path directly.

**Connecting by IP address:** RFC 6066 forbids IP literals in TLS SNI, so Perch sends
a placeholder and skips *hostname* verification for IP hosts while still validating
the certificate chain against your trust roots. The editor says so where the choice
is made. Connect by DNS name to keep full verification.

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

## Grouping connections

Folders are optional. Perch starts with none, a flat list behaves exactly as it always did,
and nothing about connecting, subscribing or publishing knows folders exist — they are a
label on the sidebar and nothing more.

Make one with the folder button at the bottom of the sidebar, or **New Folder Inside** from
a folder's context menu. New folders open straight into rename, because a folder called
*New Folder* is no more use than no folder.

Drag a connection onto a folder to file it. The row splits into bands: the middle of a
folder means *into it*, the top and bottom edges mean *beside it*, and an insertion line
shows which, indented to the level the item would land at. Profile rows have no middle, so
they split in two. Dropping into a collapsed folder opens it rather than letting the row
vanish. Folders nest as deep as you like, and dragging one carries everything inside it.

The strip below the last row is the root: drag there to take something back out to the top
level once every broker has been filed and there is no root row left to aim at.

Dragging is not the only way. **Move to** on a connection's context menu does the same
thing from the keyboard, and the broker editor grows a **Folder** field as soon as one
folder exists.

Deleting a folder never deletes connections — the menu item says so. Everything inside
moves up one level, to where you were already looking.

Two things Perch refuses, because both would lose brokers rather than lose grouping:
a folder cannot be dropped into itself or its own subtree, and a profile filed under a
folder that no longer exists reappears at the root instead of becoming invisible.

## Subscribing

Select a broker, then click **Add Subscription…** under the Subscriptions list, the
**Subscribe** toolbar button, or press `⌘L`. Enter a topic filter, pick a QoS and click
**Subscribe**, or **Everything (#)** for every topic. It subscribes immediately if
connected, and is saved to the profile so it is re-applied on every future connect and
reconnect. When you are connected but subscribed to nothing, the message list offers the
same button.

Filters are validated as you add them — `sensors/#/status` is refused with the reason,
because `#` only means anything as the last level and most brokers close the connection
over it rather than explaining.

Hover a subscription to edit, pause, mute or remove it, or right-click it for the same
actions. Double-click to edit its filter or QoS; changing the filter unsubscribes the old
one at the broker.

Pausing unsubscribes at the broker but keeps the filter in the list, so a noisy topic can
be turned off and back on without typing it again. Nothing arrives while it is paused, and
it stays paused across reconnects and relaunches. Removing unsubscribes and deletes it.

Muting hides that filter's traffic from the message stream without unsubscribing, so
nothing is missed and unmuting needs no round trip to the broker. Messages still arrive
and still appear in the topic tree — mute quiets the stream, it does not stop the feed.
A message also covered by an unmuted filter stays visible, so muting a broad filter
never hides traffic you are watching through a narrower one.

## Browsing topics

The tree pane shows the topic namespace one level at a time, with each node's
cumulative message count, rate, retained marker and latest value. Counts
accumulate upward, so a parent shows the traffic beneath it.

Only rows the expansion set makes visible are built: 50 000 topics with one branch
open costs about a thousand rows, not 50 000. Searching narrows the tree to matches
and their ancestors, so a match keeps its context, and reveals matches inside
collapsed branches.

Right-click a node to copy its topic, narrow the stream to that topic or subtree,
publish to it, send a command that fits it (see [Commands](#commands)), or clear a
retained value. Clearing publishes a zero-byte retained message — the
only way MQTT offers — so it is confirmed first and stated plainly: it stops every
future subscriber receiving the old value, not just this window.

## History and charts

Click a topic in the tree, then the **History** tab at the bottom of the main pane —
or right-click the topic and choose **Chart This Topic**, which switches to it for you.
The chart plots that topic's numeric values: a bare
numeric payload, or a field picked out of JSON by a dotted path such as
`nested.cells.0`. Fields are offered shallow-first, so a top-level `soc` comes
before `cells.0`.

What counts as a number is deliberately strict. `true` is not 1, and `{"soc":"78.4"}`
is a text field — coercing either would invent a measurement the device never
reported. Messages that lack the chosen field are skipped and counted rather than
breaking the chart, because fleets change payload shape mid-stream.

History is read from the same ring buffer as everything else, so no extra storage is
kept per topic. The scan has an explicit budget: without one, plotting a topic with
a single message in a full ring would walk a quarter of a million messages per
frame. Long series are thinned to a point limit, keeping the first and last point.

## Publishing

Click **Publish** in the toolbar, or press `⇧⌘P`, to open the publish panel beside the
stream. Its header is the broker it sends to (state dot, name, host and port) and the
button reads **Publish to *broker***, so there is no doubt where a message goes. Each
broker keeps its own draft: switching brokers in the sidebar swaps the draft too, so a
half-written message never moves to another broker. Drafts are not saved across
launches; whether the panel is open is.

The panel composes a message as text, JSON, hex, base64 or a file. Hex accepts
spaces, colons and `0x` prefixes; JSON must parse before it can be sent but is sent
exactly as typed, since publishing something other than what is on screen would be
its own kind of bug.

Wildcards are rejected in a publish topic — MQTT reserves `+` and `#` for
subscriptions, and brokers drop the connection over it. Retained sends confirm
first and say what they mean: the broker keeps the message and hands it to every
future subscriber. An empty retained payload is called out as clearing the value.

MQTT 5 properties (content type, user properties) are sent on a version 5 connection
and dropped silently on 3.1.1, so the same command works against either.

Right-click a message in the stream to **Resend** it as received (same topic, payload
and QoS, never retained), or **Edit and Resend…** to load it into the panel first.

### Placeholders

The topic, a text or JSON payload, and the response topic may contain placeholders
such as `devices/{device}/cmd`. A name is letters, digits, `_` and `-`, so JSON like
`{"a":1}` is never mistaken for one. When a draft has placeholders, the panel shows a
field for each and the topic it will actually send to. Selecting a topic in the tree
fills them in when the template fits it: `devices/{device}/cmd` takes `device` from
`devices/unit-7`, and from a sibling such as `devices/unit-7/state`. A message with a
placeholder still empty cannot be sent, and JSON is checked once the values are in.
A payload that has to contain a literal `{name}` can still be sent: give `name` the
value `{name}`.

### Commands

Name a message and click **Save** to keep it as a command on this broker; load one
by clicking it, change it and click **Update**. Hover a command and click its send
button to publish it at once, taking placeholder values from the selected topic; if
they cannot all be filled, it is loaded instead so you can type them. Right-click a
node in the tree for **Send**, which lists the commands that fit that topic, and
**Publish to This Topic…**. Commands live on the profile in `profiles.json`, in the
same `savedPublishes` field saved messages always used, so existing files load as
they are.

### Replies

After a send, the panel says where and when it went. **Show Replies** narrows the
stream to the topic's siblings (`devices/unit-7/cmd` shows `devices/unit-7/#`), which
is where most devices answer.

On MQTT 5, open **Expect a reply** and give a response topic for real
request/response. Perch tags the request with random correlation data (unless the
message already has some), subscribes to the response topic for the session without
adding it to the profile, and pairs each reply with its request: the panel lists them
as *Reply after 120 ms on …* with a preview. The last 50 sends per broker are kept,
each with its 20 most recent replies, in memory only. A response topic stays
subscribed while a send in that log waits on it, and is unsubscribed once none does.
On a 3.1.1 broker the response topic is not sent, so it asks for no values.

## Reading payloads

Payloads are shown as JSON when they are objects or arrays, as text otherwise, and
as a hex dump when they are not valid UTF-8 — never as replacement characters.

JSON is re-indented by a scanner that copies every token verbatim, so what you see
is what was published: `78.4` stays `78.4` rather than becoming
`78.400000000000006`, a 20-digit integer keeps every digit, and the publisher's key
order is preserved. Round-tripping through `JSONSerialization` would break all
three, which is why it is used only to decide whether the payload really is JSON.

Payloads over 1 MB are truncated for display with a marker, and a truncated payload
is never pretty-printed — formatting a fragment would claim a validity it does not
have.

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

Builds of your own keep passwords under their own Keychain service,
`dev.fore.Perch.dev`, so a prompt from Perch Dev or `make run` is only ever about those
passwords, never about the App Store version's under `dev.fore.Perch`. Perch Dev and
`make run` share `dev.fore.Perch.dev`, so a password saved in one is there in the other,
though macOS asks separately for each, because they are different programs.

## Limitations

Deliberate, and worth knowing before you rely on Perch:

- **No on-disk message history.** History is the in-memory ring buffer; quitting
  discards it. Dropped messages are always counted and shown rather than hidden.
- **Bounded searching.** Filtering the stream and plotting a topic each scan the most
  recent 50 000 messages, not the whole ring. Both say when they stopped early
  instead of implying they searched everything.
- **No Protobuf, CBOR or MessagePack decoding.** JSON, text and hex only.
- **Sandboxed.** Perch can read only files you chose with **Choose…**: certificates,
  keys and a file to publish. A typed path fails with a message saying so.
- **Builds of your own are ad-hoc signed by default.** That makes macOS re-ask for
  Keychain access after each rebuild; see
  [Keychain prompts on every build](#keychain-prompts-on-every-build). The App Store
  version is not affected.
- **Layout is per-app, not per-window.** The per-window approach lost the layout on
  relaunch; see the Milestone 1 notes.
- **One window.** Several brokers can be connected at once, but they share one window.

## Where your data lives

The App Store Perch and Perch Dev share nothing. `make run` shares only the dev Keychain
service with Perch Dev.

| What | Perch (App Store, `dev.fore.perch`) | Perch Dev (`make app`, `dev.fore.perch.dev`) | `make run` (unbundled) |
|---|---|---|---|
| Broker profiles | `~/Library/Containers/dev.fore.perch/Data/Library/Application Support/Perch/profiles.json` | `~/Library/Containers/dev.fore.perch.dev/Data/Library/Application Support/Perch/profiles.json` | `~/Library/Application Support/Perch/profiles.json` |
| Passwords, key passphrases | Keychain, service `dev.fore.Perch` | Keychain, service `dev.fore.Perch.dev` | Keychain, service `dev.fore.Perch.dev` |
| Window layout | `UserDefaults` under `dev.fore.perch`, key `layout.v2` | `UserDefaults` under `dev.fore.perch.dev`, key `layout.v2` | `UserDefaults` of the `Perch` executable, key `layout.v2` |

The two apps are sandboxed, so their files live inside their own containers. `make run`
is not sandboxed and uses `~/Library/Application Support/Perch` directly. It shares the
Keychain service `dev.fore.Perch.dev` with Perch Dev, but not its profiles.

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

`profiles.json` is pretty-printed, key-sorted and **contains no secrets**, so it
is safe to read, diff and share. (Certificate files are recorded as a path plus a
security-scoped bookmark, which is an opaque blob that only works for this app on this
Mac, so it is not a secret and not portable.) A test enforces this by writing a profile with a
stored password and grepping the resulting file for it.

Folders changed the file's top level from a bare array of profiles to
`{ "folders": [...], "profiles": [...] }`. The older shape still loads, so an existing
installation opens with every broker it had and the next save rewrites it. Profiles carry a
`folderID` only once they are filed, so a library with no folders produces the same profile
records it always did. Both arrays are written in the order the sidebar draws them —
depth first, folders before profiles — so the file reads top to bottom like the window.

One consequence worth knowing: a build from before this change cannot read the newer file.
Downgrading means restoring a copy of `profiles.json`.

## Keyboard

| Shortcut | Action |
|---|---|
| `⌘1` | Show/hide the connections sidebar |
| `⌘2` | Show/hide the topic tree pane |
| `⌘K` | Connect or disconnect the selected broker |
| `⌘L` | Add a subscription |
| `⇧⌘R` | Resubscribe |
| `⇧⌘P` | Show/hide the publish panel |
| `Space` | Pause or resume the stream (while the stream or the topic tree has focus) |
| `⌘F` | Search payloads |
| `⇧⌘⌫` | Clear received messages |
| `⌘↩` | Publish the composed message to the broker named on the button |

Either pane collapses to a 28 pt rail with a chevron to reopen it. Dragging a
divider past half a pane's minimum width snaps it shut. The sidebar width, the topic tree
width, the height of the payload pane and whether the publish panel is open are
remembered across launches.

## Copying messages

Select part of a payload and press `⌘C`, or `⌘A` for all of it; long lines wrap and `⌘F`
searches inside the payload. **Copy Payload** copies the message exactly as received,
without reformatting. Right-click a message row to copy its payload, topic, or the whole
message as JSON, which is also what `⌘C` copies from the message list.

## Testing notes

`swift test` must pass on a machine with no network and no Docker. The Keychain
test uses a dedicated `dev.fore.Perch.tests` service name, cleans up after
itself, and degrades to a known issue where no Keychain is available.

Integration tests run against a real `eclipse-mosquitto:2` container: connect,
subscribe with granted QoS, publish, MQTT 5, and recovery after a broker
restart. They skip automatically when Docker is absent, and
`PERCH_SKIP_DOCKER_TESTS=1 swift test` skips them deliberately.

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how
to build, test and submit changes, and [SECURITY.md](SECURITY.md) for reporting
vulnerabilities privately.

## License

Perch is licensed under the [Apache License 2.0](LICENSE). The Perch name and icon are
not covered by the license; see [TRADEMARKS.md](TRADEMARKS.md).
