# Perch

A native macOS MQTT client: connect to any broker, browse the topic namespace,
inspect payloads and publish test messages. Built to stay responsive with a
firehose pointed at it.

- MQTT 3.1.1 and 5 over TCP, TLS, mutual TLS, WebSocket and secure WebSocket
- Reconnects on its own after a broker restart or network change
- A filterable message stream with a JSON-first payload inspector
- A topic tree with per-topic counts, rates and retained values
- Publishing as text, JSON, hex, base64 or a file, with MQTT 5 properties,
  placeholders, saved commands and paired replies
- Charts of a topic's numeric values over time
- Connections grouped into folders

## Requirements

- macOS 15 or later, Apple silicon
- Swift 6.1+ toolchain (Xcode 26 or a matching command-line toolchain) to build it

## Building

```bash
make test          # run the test suite
make check         # unit tests plus bundle verification
make bench         # throughput guards, release build, prints the figures
make run           # run from the terminal, unbundled
make app           # build dist/Perch.app as Perch Dev (ad-hoc signed)
make bundle-test   # build the bundle and verify a test copy of it launches
make icon          # regenerate the app icons
make acknowledgements  # regenerate the bundled licenses after changing dependencies
open dist/Perch.app
```

`make app` builds **Perch Dev**, which has its own bundle ID, container and Keychain
service, so it can sit next to the App Store Perch without touching its data. See
[docs/development.md](docs/development.md) for the two identities, signing, where each
build keeps its data, testing and the icon.

## Using Perch

**Connecting.** For TLS, point the profile at your CA certificate; for mutual TLS add
the client certificate and its unencrypted PEM key. "Allow untrusted certificates"
exists for self-signed brokers and says plainly what it costs. Perch is sandboxed, so
certificate and key files must be picked with **Choose…**; a broker saved before the
sandbox asks you to choose them again once. When connecting by IP address, Perch skips
*hostname* verification (RFC 6066 forbids IP literals in SNI) but still validates the
certificate chain. Connect by DNS name to keep full verification.

**Folders.** Optional, and only a label on the sidebar. Create one with the folder
button at the bottom of the sidebar, then drag connections onto it or use **Move to**
on a connection's context menu. Deleting a folder moves its contents up a level; it
never deletes connections.

**Subscribing.** Select a broker and press `⌘L` (or **Add Subscription…**). Filters
are validated when you add them and saved to the profile, so they are re-applied on every
connect. Hover a subscription to edit, pause, mute or remove it. Pausing unsubscribes
at the broker but keeps the filter. Muting hides the filter's traffic from the stream
without unsubscribing, so messages still reach the topic tree.

**Browsing topics.** The tree shows the namespace one level at a time with counts
that accumulate upward. Right-click a node to copy its topic, narrow the stream to it,
publish to it, send a matching command, or clear a retained value (confirmed first,
since it affects every future subscriber).

**History and charts.** Select a topic and choose **History** in the toolbar, or choose
**Chart This Topic** from its context menu. It plots a numeric payload or a JSON field
picked by a dotted path such as `nested.cells.0`. Numbers are strict: `true` and
`"78.4"` are not plotted, and messages without the field are skipped and counted.

**Publishing.** Press `⇧⌘P` to open the publish panel. Each broker keeps its own
draft, and the button names the broker it sends to. JSON must parse but is sent exactly
as typed. Wildcards in the topic are refused, and retained sends are confirmed first.
MQTT 5 properties are dropped on a 3.1.1 connection, so the same command works on both.
Right-click a message in the stream to **Resend** or **Edit and Resend…** it.

- *Placeholders:* a topic or payload such as `devices/{device}/cmd` gets a field per
  placeholder, filled in from the topic selected in the tree when it fits.
- *Commands:* name a message and click **Save** to keep it on the broker. Send it from
  the panel or from **Send** on a tree node's context menu.
- *Replies:* **Show Replies** narrows the stream to the topic's siblings. On MQTT 5,
  **Expect a reply** sets a response topic and correlation data and pairs each reply
  with its request.

**Reading payloads.** JSON objects and arrays are pretty-printed, other UTF-8 as text,
and anything else as a hex dump. The JSON formatter copies every token verbatim, so
`78.4` stays `78.4`, big integers keep every digit and key order is preserved. Payloads
over 1 MB are truncated for display and not pretty-printed. **Copy Payload** copies the
message exactly as received; right-click a row to copy its topic or the whole message
as JSON.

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

Pane sizes and whether the publish panel is open are remembered across launches.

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
  [Keychain prompts on every build](docs/development.md#keychain-prompts-on-every-build).
  The App Store version is not affected.
- **Layout is per-app, not per-window.** The per-window approach lost the layout on
  relaunch; see the [Milestone 1 notes](docs/plans/2026-09-09-perch-milestone-1.md).
- **One window.** Several brokers can be connected at once, but they share one window.

## Your data

Broker profiles are saved in `profiles.json` inside the app's container, which
**contains no secrets** and is safe to read, diff and share. Passwords and key
passphrases are kept in the Keychain. Message history is never written to disk. See
[Where data lives](docs/development.md#where-data-lives) for exact paths.

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how
to build, test and submit changes, and [SECURITY.md](SECURITY.md) for reporting
vulnerabilities privately.

## License

Perch is licensed under the [Apache License 2.0](LICENSE). The Perch name and icon are
not covered by the license; see [TRADEMARKS.md](TRADEMARKS.md).
