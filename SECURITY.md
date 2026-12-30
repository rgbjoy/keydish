# Security policy

## Report a vulnerability privately

Use [GitHub's private vulnerability report form](https://github.com/rgbjoy/swift-agentvault/security/advisories/new) for suspected credential leaks, approval bypasses or other security issues. Keep sensitive details out of public issues and pull requests.

Include the commit you tested, your macOS version, the relevant permission settings and the smallest steps that reproduce the problem. Describe what you expected and what happened instead.

Use a disposable entry with a made-up value. Leave out real credentials, verification codes, Keychain exports, personal paths and unredacted logs, even in private reports.

## Scope

This developer preview is built from source. Please check the latest `main` branch if you can do so safely. The [security overview](README.md#what-the-controls-protect) explains which checks the app and CLI perform and what happens once a program receives a credential.
