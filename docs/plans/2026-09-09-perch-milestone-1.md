# Perch Milestone 1 Implementation Plan — Foundation

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.
> Design: `docs/plans/2026-09-09-perch-design.md`. Later milestones get their own plan documents.

**Goal:** A launchable, ad-hoc-signed `Perch.app` shell with the complete broker-profile
data model persisted to JSON, secrets isolated in the macOS Keychain, and a green
terminal-runnable test suite.

**Architecture:** SwiftPM package with two targets — `PerchCore` (all logic, no UI, fully
testable via `swift test`) and `Perch` (thin SwiftUI executable). Secrets go through a
`SecretStore` protocol so tests use an in-memory fake and never touch the real Keychain.
Profile persistence takes an injected directory so tests write to temporary directories.

**Tech Stack:** Swift 6, SwiftPM, Swift Testing (`import Testing`), SwiftUI, Keychain Services.
No `mqtt-nio` yet — it arrives in Milestone 2, keeping this milestone dependency-free and fast.

---

## Task 1: Package skeleton

**Files:**
- Create: `Package.swift`, `Sources/PerchCore/Perch.swift`, `Sources/Perch/main.swift`,
  `Tests/PerchCoreTests/SmokeTests.swift`

**Step 1: Write the failing test**

```swift
import Testing
@testable import PerchCore

@Test func packageIdentifiesItself() {
    #expect(Perch.name == "Perch")
}
```

**Step 2: Run it and confirm it fails**

Run: `swift test`
Expected: compile failure — no `Perch` type.

**Step 3: Minimal implementation** — `public enum Perch { public static let name = "Perch" }`

**Step 4:** `swift test` → PASS.

**Step 5: Commit** `feat: add SwiftPM package skeleton`

---

## Task 2: Core value types

**Files:**
- Create: `Sources/PerchCore/Broker/Transport.swift`, `QoS.swift`, `Subscription.swift`,
  `LastWill.swift`, `SavedPublish.swift`, `TLSConfig.swift`, `BrokerProfile.swift`
- Test: `Tests/PerchCoreTests/BrokerProfileTests.swift`

Every type is `Codable`, `Sendable`, `Equatable`.

**Tests to write first, one at a time:**

1. `defaultPortMatchesTransport` — `.tcp` → 1883, `.tls` → 8883, `.ws` → 80, `.wss` → 443
2. `profileRoundTripsThroughJSON` — encode then decode yields an equal value
3. `decodingToleratesMissingOptionalFields` — a minimal JSON object (`id`, `name`, `host`)
   decodes with sane defaults, so hand-edited config files keep working
4. `generatedClientIDIsPrefixedAndUnique` — starts with `perch-`, two calls differ
5. `subscriptionRejectsEmptyFilter` — validation returns an error, not a crash

Each: write test → `swift test` fails → implement → passes → commit.

**Step: Commit** `feat: add broker profile model`

---

## Task 3: Profile persistence

**Files:**
- Create: `Sources/PerchCore/Store/ProfileStore.swift`
- Test: `Tests/PerchCoreTests/ProfileStoreTests.swift`

`ProfileStore` takes a directory URL in its initializer — never hardcodes
Application Support — so tests use `FileManager.default.temporaryDirectory`.

**Tests first:**

1. `savingThenLoadingReturnsSameProfiles`
2. `loadingFromEmptyDirectoryReturnsNoProfiles` — a first launch must not throw
3. `loadingCorruptJSONThrowsDescriptiveError` — write `"{ not json"`, expect a
   `ProfileStoreError` mentioning the file path; never silently discard user config
4. `saveIsAtomic` — the written file is complete JSON; save via temp file + `replaceItem`
5. `defaultDirectoryIsApplicationSupportPerch` — assert the path ends with
   `Application Support/Perch`

**Commit** `feat: persist broker profiles as JSON`

---

## Task 4: Secret storage

**Files:**
- Create: `Sources/PerchCore/Store/SecretStore.swift` (protocol + `InMemorySecretStore`),
  `Sources/PerchCore/Store/KeychainSecretStore.swift`
- Test: `Tests/PerchCoreTests/SecretStoreTests.swift`

```swift
public protocol SecretStore: Sendable {
    func setSecret(_ value: String?, for key: SecretKey) throws
    func secret(for key: SecretKey) throws -> String?
}
public struct SecretKey: Hashable, Sendable {   // profile UUID + kind
    public enum Kind: String, Sendable { case password, keyPassphrase }
    public let profileID: UUID
    public let kind: Kind
}
```

**Tests first:**

1. `storedSecretIsReadBack` (against `InMemorySecretStore`)
2. `missingSecretReturnsNil`
3. `settingNilDeletesSecret`
4. `secretsAreScopedPerProfileAndKind` — same UUID, different kind → different values
5. **`profileJSONNeverContainsSecrets`** — the important one: build a profile with
   username `"admin"`, store password `"hunter2"`, save via `ProfileStore`, then read the
   file as text and `#expect(!text.contains("hunter2"))`
6. `keychainRoundTrip` — real `KeychainSecretStore` against a test service name
   (`dev.fore.Perch.tests`), with cleanup; skipped when the Keychain is unavailable
   (`withKnownIssue` / trait) so CI on a bare machine stays green

**Commit** `feat: keep broker secrets in the macOS Keychain`

---

## Task 5: App shell with collapsible panes

**Files:**
- Create: `Sources/Perch/PerchApp.swift`, `Sources/Perch/RootView.swift`,
  `Sources/Perch/LayoutState.swift`
- Delete: `Sources/Perch/main.swift`
- Test: `Tests/PerchCoreTests/LayoutStateTests.swift` (logic lives in `PerchCore`)

UI is deliberately empty content — placeholders reading "No connection selected".
What matters is the pane behaviour agreed in the design.

**Tests first** (pure logic, no UI):

1. `togglingSidebarFlipsVisibility`
2. `collapsedPaneWidthIsRailWidth` — collapsed tree pane reports 28 pt
3. `restoringAPaneReturnsItsPreviousWidth` — collapse at 320 pt, restore → 320 pt
4. `widthIsClampedToMinimumAndMaximum`

**Then the UI:** `NavigationSplitView` with `columnVisibility` bound to `LayoutState`;
tree pane as an `HSplitView` child; `⌘1` / `⌘2` commands in a `CommandMenu`;
`@SceneStorage` for persistence.

**Manual verification:** `swift run Perch` opens a window; `⌘1` and `⌘2` collapse and
restore; widths survive relaunch.

**Commit** `feat: add app shell with collapsible panes`

---

## Task 6: Bundle the .app

**Files:**
- Create: `scripts/build-app.sh`, `Resources/Info.plist`, `Resources/Perch.entitlements`,
  `Makefile`
- Test: `Tests/scripts/test-build-app.sh`

`build-app.sh` must: `swift build -c release --arch arm64`; assemble
`dist/Perch.app/Contents/{MacOS,Resources}`; copy the binary and `Info.plist`
(`CFBundleIdentifier dev.fore.Perch`, `LSMinimumSystemVersion 15.0`,
`NSHighResolutionCapable`, `LSApplicationCategoryType public.app-category.developer-tools`);
`codesign --force --sign - --entitlements Resources/Perch.entitlements --options runtime`.
It must `set -euo pipefail` and fail loudly.

**Test first:** a shell test asserting, after running the script, that
`dist/Perch.app/Contents/MacOS/Perch` exists, `codesign --verify` succeeds, and
`plutil -lint` passes on the plist.

**Manual verification:** `open dist/Perch.app` launches with the Perch icon in the Dock.

**Commit** `feat: build an ad-hoc signed Perch.app`

---

## Task 7: README and developer docs

**Files:** Create `README.md`; Modify `Makefile`

Cover: what Perch is, requirements (macOS 15+, Apple silicon, Swift 6),
`make test` / `make run` / `make app`, where profiles and secrets are stored, and a
pointer to the design document. Note that Docker-backed integration tests arrive in
Milestone 2 and are skipped when Docker is absent.

**Commit** `docs: add README`

---

## Definition of done

- `swift test` green, with no test depending on machine state or network
- `swift run Perch` opens a window whose panes collapse and restore via `⌘1` / `⌘2`
- `make app && open dist/Perch.app` launches a signed bundle
- `profiles.json` written to a temp dir in tests provably contains no secret material
- Every task committed separately with its tests
