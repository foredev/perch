# Security policy

## Reporting a vulnerability

Please do not report security problems in public issues.

Report them privately through GitHub instead: go to the repository's **Security** tab
and choose **Report a vulnerability**. Only the maintainers can see the report.

Include what you found, how to reproduce it, and which version of Perch you used. We
will confirm that we received it, keep you updated while we work on a fix, and credit
you in the release notes unless you'd rather we didn't.

## Supported versions

Security fixes go into the latest release only.

## Scope

Things we especially want to hear about:

- Broker passwords or key passphrases leaking anywhere outside the macOS Keychain,
  for example into `profiles.json`, logs or crash reports
- TLS certificate or hostname verification being skipped when it shouldn't be
- Crashes or memory exhaustion caused by malicious payloads or topic names sent by a
  broker
