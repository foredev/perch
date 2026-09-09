# Perch Milestone 8 Implementation Plan — Transports, Hardening, Documentation

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.
> Design: `docs/plans/2026-09-09-perch-design.md`. Milestone 7: `2026-09-09-perch-milestone-7.md`.

**Goal:** Close the gap between what `PerchCore` can configure and what Perch has actually
done. WebSocket, TLS and mutual TLS connections are proved over real sockets against a
TLS-configured broker, are reachable from the UI, and the remaining hot-path scan gets a
budget. Then the documentation matches the product.

**Architecture:** No new subsystems. The TLS mapping and transports have been unit-tested
since Milestone 2 against generated certificates but never exercised over a socket — this
milestone removes that "implemented but unproven" caveat, and adds the editor fields that
make them usable.

**Tech Stack:** As Milestone 7, plus a TLS- and WebSocket-configured `eclipse-mosquitto`.

---

## Task 1: A broker with every listener

**Files:**
- Modify: `Tests/PerchCoreTests/Support/MosquittoContainer.swift`,
  `Tests/PerchCoreTests/Support/TestCertificates.swift`

Generate a CA, a server certificate with `subjectAltName=IP:127.0.0.1,DNS:localhost`, and a
client certificate; configure listeners for plain TCP, WebSocket, TLS, TLS with
`require_certificate`, and secure WebSocket.

Verified by the tests below rather than by inspection: a misconfigured listener shows up as
a connection failure, which is exactly what the failure-path tests assert.

## Task 2: Transport integration tests

**Files:** `Tests/PerchCoreTests/TransportTests.swift`

**Tests (all skipped without Docker):**
1. `connectsOverWebSocket` — `ws://127.0.0.1:<port>/mqtt`
2. `webSocketCarriesMessagesBothWays` — subscribe and publish over ws
3. `connectsOverTLSWithAPrivateCA` — trust roots from the generated CA
4. `tlsFailsWithoutTheCAAndSaysWhy` — the error names a certificate problem, not a
   generic failure
5. `allowUntrustedConnectsToAPrivateCA` — the escape hatch works, and is the only way
   this connection succeeds
6. `mutualTLSConnectsWithAClientCertificate`
7. `mutualTLSIsRefusedWithoutAClientCertificate` — the broker requires one
8. `connectsOverSecureWebSocket` — wss with the private CA
9. `wrongPortFailsQuicklyRatherThanHanging` — a 1 s connect timeout is respected

## Task 3: TLS and WebSocket fields in the editor

**Files:** `Sources/Perch/BrokerEditor.swift`
**Test:** `Tests/PerchCoreTests/BrokerProfileTests.swift`

The editor gains a TLS section — CA certificate, client certificate, client key, and an
"allow untrusted" toggle carrying a visible warning — shown only for encrypted transports,
plus a WebSocket path field for `ws`/`wss`. Without these, the transports the core supports
are unreachable, which is the same as not supporting them.

**Tests first:** `webSocketPathDefaultsToMQTT`, `webSocketPathIsPersisted`,
`tlsPathsArePersisted`.

## Task 4: The last unbounded scan

**Files:**
- Modify: `Sources/PerchCore/Ingest/MessageStream.swift`
- Test: `Tests/PerchCoreTests/MessageStreamTests.swift`

With an active filter, `rows()` scans the whole ring. Give it the same explicit budget as
`TopicHistory`, so a filter matching nothing in a 250 000-message ring costs a bounded scan
per frame.

**Tests first:**
1. `filteredScanIsBounded` — comparison, not clock
2. `budgetIsReportedSoTheUICanSayHistoryWasNotFullySearched`
3. `anUnfilteredStreamStillStopsAtTheRowLimit`

## Task 5: Documentation and release notes

**Files:** `README.md`, `docs/plans/2026-09-09-perch-design.md`

Update status, document the transports with a worked mTLS example, and add an honest
"Limitations" section: no on-disk history, no Protobuf/CBOR decoding, ad-hoc signing only,
per-app rather than per-window layout, and the scan budgets' consequences.

**Commit** per task, as usual.

---

## Definition of done

- ws, wss, TLS and mutual TLS each proved over a real socket
- A TLS failure reports a certificate reason, not "connection failed"
- Every transport reachable from the editor
- No unbounded per-frame scan remains
- `swift test` green with and without Docker, measured


---

## Outcome

Complete. 397 tests green, measured with Docker (38 s) and without, plus bundle checks.

**The milestone earned its place immediately.** TLS to an IP address had never worked.
RFC 6066 forbids IP literals in SNI, NIOSSL enforces it, and mqtt-nio passes the host
through unchanged, so every TLS connection to `127.0.0.1` or a LAN address threw
`cannotUseIPAddressInSNI` before the handshake began. Four milestones of unit tests
had passed over it, because the mapping they checked was correct — only the socket
disagreed.

The tests made the diagnosis unambiguous: TLS to `localhost` connected while TLS to
`127.0.0.1` did not, and disabling verification changed nothing, which ruled out
certificates. Perch now sends a placeholder SNI for IP hosts and drops hostname
verification for those only, while still validating the chain.

Ten transport tests run against a broker carrying plain, WebSocket, TLS, mutual-TLS
and secure-WebSocket listeners. Verified in the running app as well: a TLS profile
pointed at `127.0.0.1:8883` with a private CA connected, subscribed, and took 30
messages at 14.9/s.

Two further gaps closed:

**The transports were unreachable.** `PerchCore` could configure TLS and WebSocket
since Milestone 2, but the editor had no fields for any of it. A transport the UI
cannot configure is, to a user, not supported.

**The last unbounded scan.** `MessageStream.rows()` walked the whole ring on every
frame when a filter was active. It now has the same explicit budget as `TopicHistory`
and reports when it could not search everything.
