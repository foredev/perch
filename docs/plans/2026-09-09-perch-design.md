# Perch — a native macOS MQTT client

**Date:** 2026-09-09
**Status:** Implemented. All eight milestones complete; 397 tests.

Deviations from this design, each recorded in the milestone document that made it:
per-app rather than per-window layout persistence (Milestone 1), a hand-rolled split
instead of `HSplitView` (Milestone 1), history and charts in the main pane rather than
under the tree (Milestone 7), and JSON re-indented by a token scanner rather than
re-serialized, which also preserves key order (Milestone 4).

## Purpose

A general-purpose, broker-agnostic MQTT client for macOS: connect to any broker,
browse the topic namespace, inspect payloads, and publish test messages. Native,
arm64-first, and fast enough to point at a firehose.

Not a Fore-specific dashboard — it must be useful against any broker — though the
first target is the `eclipse-mosquitto` broker and JSON payloads used by
`ForeIoTManagementSystem`.

## Requirements

| Area | Decision |
|---|---|
| Transports | TCP, TLS, WebSocket, Secure WebSocket |
| Protocol | MQTT 3.1.1 **and** MQTT 5 (user properties, reason codes, session expiry, correlation data) |
| Auth | Username/password, client certificates (mTLS), custom/self-signed CA |
| Throughput | Thousands of messages/second, sustained, without UI stalls |
| Retention | In-memory window (ring buffer). No on-disk history — explicitly out of scope |
| Connections | Multiple saved profiles, several live simultaneously |
| Secrets | macOS Keychain only; never in config files |
| Payloads | JSON-first pretty-printing, plain-text fallback, hex for binary |
| Platform | macOS 15+, Apple silicon |

## Stack

- Swift 6 / SwiftUI, SwiftPM (no `.xcodeproj`)
- [`swift-server-community/mqtt-nio`](https://github.com/swift-server-community/mqtt-nio) **2.13.x**
  — SwiftNIO-based, covers MQTT 5, ws/wss and mTLS. (3.0 is alpha only; not used.)
- Swift Charts for numeric history
- `Table` (NSTableView-backed) for high-row-count lists
- Keychain Services for secrets, `NWPathMonitor` for connectivity

Rejected: CocoaMQTT (thinner MQTT 5 coverage, less throughput headroom);
Tauri (webview UI, two languages); Electron (performance).

## Layout

```
perch/
├── Package.swift                 # macOS 15+, swift-tools 6.1
├── Sources/
│   ├── PerchCore/                # library: no UI, fully testable from terminal
│   │   ├── Broker/               # profiles, ConnectionActor, mqtt-nio glue
│   │   ├── Ingest/               # MessageRing, TopicTree, rate meters
│   │   ├── Payload/              # format detection + formatting
│   │   └── Store/                # profile persistence + Keychain
│   └── Perch/                    # SwiftUI app target (thin)
├── Tests/PerchCoreTests/
└── scripts/build-app.sh          # assembles + ad-hoc signs Perch.app
```

All logic lives in `PerchCore` so the whole suite runs with `swift test`, with no
GUI automation required.

## Architecture

Two invariants carry the performance requirement:

1. **The network never waits on the UI.**
2. **The UI never renders more often than a display refresh.**

```
mqtt-nio (NIO event loop, off-main)
   → ConnectionActor: decode header, wrap in Message (struct, no class boxing)
   → append to MessageRing (fixed capacity, e.g. 250k msgs / 256 MB payloads)
   → update TopicTree node: latest payload, count, EWMA rate
   → mark dirty
        ⟂  (no UI work at all up to here)
UI: a 60 Hz coalescing publisher drains "dirty" once per frame
   → SwiftUI reads snapshots; lists are NSTableView-backed
```

10 000 msg/s therefore costs ~60 UI updates/s, not 10 000. Payloads are stored
once as bytes and referenced by index; no string conversion happens until
something is actually visible. **Pause** stops the drain while ingest continues
filling the ring. Collapsing a pane stops its drain work too.

### Concurrency

One `ConnectionActor` per profile, each owning its own `MQTTClient`. Profiles run
live and independently with no shared mutable state.

## Data model

```swift
struct BrokerProfile: Codable, Identifiable, Sendable {
    var id: UUID
    var name: String                    // "Fore prod", "local mosquitto"
    var transport: Transport            // .tcp / .tls / .ws / .wss
    var host: String, port: Int
    var clientID: String                // default "perch-<short-uuid>"
    var version: MQTTVersion            // .v3_1_1 / .v5
    var username: String?               // password → Keychain, never here
    var tls: TLSConfig?                 // CA, client cert + key, allowUntrusted
    var cleanStart: Bool
    var keepAlive: TimeInterval
    var sessionExpiry: TimeInterval?
    var lastWill: LastWill?
    var subscriptions: [Subscription]   // filter, QoS, colour, muted
    var savedPublishes: [SavedPublish]
}
```

Persisted as `~/Library/Application Support/Perch/profiles.json`. Passwords and
key passphrases live in the Keychain under `dev.fore.Perch`, keyed by profile
UUID, keeping the JSON file diffable and shareable.

### Connection lifecycle

State is one of `disconnected / connecting / connected / reconnecting(in Ns) / failed(reason)`.

- **Reconnect:** exponential backoff 1s → 2 → 4 → … capped at 30s, ±20% jitter,
  driven off mqtt-nio's disconnect callback.
- Subscriptions are re-established from the profile on reconnect. If the broker
  reports `sessionPresent: false`, the event log records that queued/session state was lost.
- `NWPathMonitor` triggers reconnects on sleep/wake and network change rather than
  waiting for a TCP timeout.
- **mTLS:** `NIOSSLContext` built from PEM or PKCS#12. `allowUntrusted` is a
  per-profile toggle showing a persistent orange warning badge — never a silent default.
- Connects, disconnects, subscribes and errors go to a per-profile **event log**,
  separate from the message stream.

## Interface

```
┌─ Perch ───────────────────────────────────────────────────────────────┐
│ ⊕ ● Fore prod      │ Tree │ Stream │ Publish │      ⏸  1 842 msg/s   │
│   ● local mosq     ├──────┴────────┴─────────┴──────────────────────  │
│   ○ staging        │ ▾ fore                  │ tele/unit-7/status    │
│                    │   ▾ tele                │ ─────────────────────  │
│ ── Subscriptions ─ │     ▾ unit-7      12.4/s│ {                     │
│ ● fore/tele/#   0  │       ● status  ⟲    47 │   "soc": 78.4,        │
│ ● fore/cmd/+    1  │       ● power       1.2k│   "mode": "charging"  │
│ ○ $SYS/# (muted)   │     ▸ unit-8       0.9/s│ }                     │
│                    │   ▸ cmd                 │ ──── soc ───────────  │
│ ⊕ Add subscription │                         │    ╭─╮   ╭╮  ╭──╮    │
│                    │  4 812 topics           │ ╭──╯ ╰───╯╰──╯  ╰─   │
└────────────────────┴─────────────────────────┴───────────────────────┘
```

**Collapsible panes.** `⌘1` toggles the connections/subscriptions sidebar, `⌘2`
the topic-tree pane. Both are drag-resizable and collapse to a 28 pt rail with a
`▸` chevron. Widths and collapsed state persist across launches in `UserDefaults`
(`@AppStorage`), with the stored string as the single source of truth.

Implemented as a `NavigationSplitView` with bound `columnVisibility`; the detail
column is a hand-rolled `HStack` plus draggable divider rather than `HSplitView`,
because `HSplitView` ignores `idealWidth` and would bypass the tested pane rules.

*Changed during Milestone 1:* persistence was specified as per-window
`@SceneStorage`, but that lost the layout on relaunch — a fresh scene session
starts with empty storage and the default was written back over the saved value.
It is now per-app, which is also what a single-window-per-broker app implies.

**Tree.** Outline of the topic namespace; each node shows latest payload preview,
total count and EWMA rate. `⟲` marks retained. Right-click a retained topic →
**Clear retained** (publishes an empty retained payload; confirms first, because
it mutates broker state). Nodes inherit their subscription's colour. Children are
lazily materialized on expand.

**Stream.** Chronological table of every message — time, topic, QoS, retained,
size, payload preview — virtualized so 250 000 rows scroll smoothly. Composable
filters: topic glob (`fore/+/status`), payload substring/regex, QoS,
retained-only, per-subscription colour toggles. `Space` pauses.

**Detail pane.** Full payload, JSON-first: pretty-printed, collapsible nodes,
syntax colour; plain text fallback; hex + ASCII for binary. MQTT 5 user
properties, correlation data and response topic listed underneath.

**History + chart.** The selected topic's recent values as a list, plus a Swift
Chart when values are numeric. For JSON payloads a small path picker chooses the
field to plot (`soc`, `power`). The chart reads the ring buffer, so it costs nothing extra.

**Publish.** Topic, payload editor (text/JSON/hex/base64/file), QoS, retain,
MQTT 5 properties; JSON validated as you type. Save as a named message on the
profile and re-fire, or `⌘↩` to send.

## Behaviour under load & edge cases

- **Backpressure.** Fixed-capacity ring (default 250 000 messages / 256 MB payload
  budget, both configurable). When full it overwrites oldest and increments a
  visible `dropped` counter. Memory never grows unbounded; the connection is never
  stalled to protect the UI.
- **Topic explosion.** Tree caps at a configurable 200 000 nodes; beyond that
  messages still stream but no new nodes are created, with a banner explaining why.
- **Huge payloads.** Over 1 MB shows a truncated preview plus an explicit
  "show full payload" action, so a 50 MB message can't hang a frame.
- **Malformed input.** Non-UTF8 payloads fall back to hex, not replacement
  characters. Invalid JSON shows the parse error inline with raw text intact.
- **Publish safety.** Retained publishes to wildcard-looking topics, and
  "clear retained", both confirm first.
- **Errors surface.** TLS handshake failures, bad credentials (MQTT 5 reason
  codes) and refused subscriptions all appear in the event log with the real reason string.

## Testing

Swift Testing, all against `PerchCore`; built test-first, per commit.

- **Ring buffer:** wraparound, drop accounting, concurrent append + snapshot under `--sanitize=thread`
- **Topic tree:** wildcard matching (`+`, `#`, `$SYS` exclusion), node caps, retained transitions
- **Payload:** format detection, hex formatting, truncation boundaries, non-UTF8 input
- **Profiles:** Codable round-trip, plus a test asserting no secret ever appears in
  the JSON (the file is grepped for the password)
- **Reconnect:** backoff sequence and jitter bounds via an injected clock — deterministic and instant
- **Integration:** real `eclipse-mosquitto` in Docker — connect, sub, pub, retained,
  LWT, mTLS. Skipped automatically when Docker is absent, so `swift test` always
  passes on a bare machine.
- **Throughput regression:** publish 100 000 messages through a local broker and
  assert ingest completes under a threshold, so a future change cannot silently make it slow.

## Build & distribution

```bash
swift build -c release --arch arm64    # or: make app
./scripts/build-app.sh                 # → Perch.app, ad-hoc signed, ~5 MB
```

`build-app.sh` assembles the bundle, writes `Info.plist`
(`LSMinimumSystemVersion 15.0`, bundle id `dev.fore.Perch`), copies the icon and
runs `codesign -s -` with the hardened runtime and Keychain entitlement.
Notarization is documented as a later step; not required for personal machines.

## Milestones

1. Package skeleton, profile model + Keychain, `.app` script — *launchable empty shell*
2. Connection actor + mqtt-nio (TCP/TLS, v3.1.1 & v5), event log, reconnect — *connects*
3. Ingest: ring buffer, topic tree, rate meters, frame-coalesced drain — *sees messages*
4. Stream + detail pane + payload formatting — *usable*
5. Tree pane, collapsible layout, retained tools — *browsable*
6. Publish panel + saved messages
7. History + Swift Charts
8. ws/wss + mTLS, throughput hardening, docs

## Out of scope (YAGNI)

- On-disk message history / long-term storage
- Protobuf, CBOR, MessagePack decoders
- Homebrew cask, notarized public release
- Fore-specific schema decoding
- iOS / cross-platform builds
