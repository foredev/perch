# Perch

A native macOS MQTT client: connect to any broker, browse the topic namespace,
inspect payloads and publish test messages. Built to stay responsive with a
firehose pointed at it.

## Status

Milestones 1–2 of 8 complete. Perch connects to real brokers over TCP and TLS
speaking MQTT 3.1.1 and 5, applies a profile's subscriptions, publishes, logs
every lifecycle event with its real reason, and reconnects on its own after a
broker restart or a network change. Message display arrives in Milestone 3 — the
detail pane currently shows the connection event log. See
[`docs/plans/2026-09-09-perch-design.md`](docs/plans/2026-09-09-perch-design.md)
for the full design and
[`docs/plans/2026-09-09-perch-milestone-1.md`](docs/plans/2026-09-09-perch-milestone-1.md)
for the current plan.

## Requirements

- macOS 15 or later, Apple silicon
- Swift 6.1+ toolchain (Xcode 26 or a matching command-line toolchain)

## Building

```bash
make test          # run the test suite
make run           # run from the terminal, unbundled
make app           # build dist/Perch.app (ad-hoc signed)
make bundle-test   # build the bundle and verify it launches
make check         # both test suites
open dist/Perch.app
```

The bundle is ad-hoc signed, which is enough for your own machines. Distributing
it to others would mean signing with a Developer ID identity and notarizing —
change the `--sign -` in `scripts/build-app.sh` and add an `xcrun notarytool`
step.

## Layout

| Path | Purpose |
|---|---|
| `Sources/PerchCore` | All logic — models, connections, persistence, secrets, layout state. No UI, no AppKit. |
| `Sources/Perch` | SwiftUI app shell. Deliberately thin. |
| `Tests/PerchCoreTests` | Unit tests, runnable with `swift test` on a bare machine. |
| `Tests/scripts` | Shell tests for the bundle. |
| `scripts/build-app.sh` | Assembles and signs `dist/Perch.app`. |
| `scripts/ui/` | Tools to drive and measure the running app; see its README. |

Logic lives in `PerchCore` so behaviour is verifiable from the terminal without
driving the GUI. Pane collapse/restore, for instance, is plain testable model
code rather than view state.

## Where your data lives

| What | Where |
|---|---|
| Broker profiles | `~/Library/Application Support/Perch/profiles.json` |
| Passwords, key passphrases | macOS Keychain, service `dev.fore.Perch` |
| Window layout | `UserDefaults` under `dev.fore.Perch`, key `layout.v1` |

`profiles.json` is pretty-printed, key-sorted and **contains no secrets**, so it
is safe to read, diff and share. A test enforces this by writing a profile with a
stored password and grepping the resulting file for it.

## Keyboard

| Shortcut | Action |
|---|---|
| `⌘1` | Show/hide the connections sidebar |
| `⌘2` | Show/hide the topic tree pane |
| `⌘K` | Connect or disconnect the selected broker |
| `⇧⌘R` | Resubscribe |

Either pane collapses to a 28 pt rail with a chevron to reopen it. Dragging a
divider past half a pane's minimum width snaps it shut.

## Testing notes

`swift test` must pass on a machine with no network and no Docker. The Keychain
test uses a dedicated `dev.fore.Perch.tests` service name, cleans up after
itself, and degrades to a known issue where no Keychain is available.

Integration tests run against a real `eclipse-mosquitto:2` container: connect,
subscribe with granted QoS, publish, MQTT 5, and recovery after a broker
restart. They skip automatically when Docker is absent, and
`PERCH_SKIP_DOCKER_TESTS=1 swift test` skips them deliberately.
