# Security policy

## Report a vulnerability privately

Use [GitHub's private vulnerability report form](https://github.com/rgbjoy/keydish/security/advisories/new) for suspected credential leaks, approval bypasses or other security issues. Keep sensitive details out of public issues and pull requests.

Include the commit you tested, your macOS version, the relevant permission settings and the smallest steps that reproduce the problem. Describe what you expected and what happened instead.

Use a disposable entry with a made-up value. Leave out real credentials, verification codes, Keychain exports, personal paths and unredacted logs, even in private reports.

## Scope

Include the installed version, build number and whether you built from source or used an official download. Vault operations and the CLI work offline. Approved programs may use the network. Signing, automation and human-only access have different security boundaries. The [security overview](README.md#what-the-controls-protect) explains which checks the app and CLI perform and what happens once a program receives a credential.

The official Mac app can check for updates on request or with permission. The update service sees ordinary HTTPS request metadata, including an IP address and user agent. Sparkle requires signed release information bound to the Keydish bundle identifier and verifies the archive signature before extraction. System profiling is disabled. A separate purchase code authorizes access to official builds. Never include a purchase code or request headers in a report. A lost code or unavailable update service cannot lock a local vault.
