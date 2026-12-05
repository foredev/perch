# Contributing to Perch

Thanks for your interest in Perch. Bug reports, ideas and pull requests are all welcome.

## Before you start

- **Bugs:** open an issue with the bug report template. Say which broker you were
  connected to, which MQTT version and transport, and how to reproduce it.
- **Features:** open an issue to discuss the idea before writing a large change, so
  we can agree on the approach first.
- **Security problems:** do not open a public issue. See [SECURITY.md](SECURITY.md).

## Building and testing

You need macOS 15 or later on Apple silicon and a Swift 6.1+ toolchain (Xcode 26 or
a matching command-line toolchain).

```bash
make test          # unit tests
make check         # unit tests plus bundle verification
make app           # build dist/Perch.app as Perch Dev (dev.fore.perch.dev)
```

`make app` builds Perch Dev, which has its own bundle ID, container and Keychain service,
so it can sit next to the App Store Perch without touching its data. See
[docs/development.md](docs/development.md).

`swift test` must pass on a machine with no network and no Docker. Integration tests
run against a real `eclipse-mosquitto:2` container when Docker is available and skip
otherwise. See [docs/development.md](docs/development.md#testing) for details.

## Pull requests

- Keep each pull request focused on one change.
- Put logic in `PerchCore` and cover it with tests. `Sources/Perch` is the SwiftUI
  shell and is kept deliberately thin.
- Run `make check` before opening the pull request.
- Write commit messages in the imperative, prefixed with a type, for example
  `feat: group connections into folders` or `fix: select a broker inside a folder`.
- Update the README when behaviour a user would notice changes.

## Continuous integration

CI does not run automatically on pull requests. A maintainer at Fore starts it by
hand once a pull request has been looked at, so don't worry if no checks appear
straight away.

## License

Perch is licensed under the [Apache License 2.0](LICENSE). By submitting a pull
request you agree that your contribution is licensed under the same terms, as
described in section 5 of the license.

The license covers the code, not the Perch name or icon. See
[TRADEMARKS.md](TRADEMARKS.md).

## Code of conduct

Everyone taking part is expected to follow the [Code of Conduct](CODE_OF_CONDUCT.md).
