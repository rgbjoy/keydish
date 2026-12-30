# Keydish owner acceptance check

Run this before distributing a Mac build. A person at the Mac needs to evaluate the real approval windows, authentication and visibility of the test value. Record any untested step as pending.

## Build check

```sh
./Tests/owner-check.sh --self-check
```

This compiles the full SwiftUI app, CLI and cleanup fixture in one test executable, signs it ad hoc with hardened runtime, and checks its signing identifier and test service markers. It never runs the executable or asks for authentication. A successful build check gives no evidence that a human approval or recovery succeeded.

## Window check

```sh
./Tests/owner-check.sh --window-check
```

This opens a temporary app with a private pasteboard and a disposable Keychain service. It checks that closing the vault clears the test clipboard, leaves a menu bar icon, and allows reopening from the menu and Finder. It also tests the Settings shortcut, opening Activity from the menu bar and quitting the app. The interactive owner checks still quit on window close.

## Signed command check

```sh
./Tests/owner-check.sh --signed-check
```

This requires an Apple Development identity. It runs the optimized app through its CLI with prompts disabled and disposable Keychain records. It checks owner protection for newly generated credentials and signing keys, remembers a synthetic test command through the fixture, checks the scope of repeat requests, pauses and resumes, spends a one-run grant, and checks isolated damage and missing settings. It never starts the GUI or approves a request. The guided check below is still required.

## Short revocation check

```sh
./Tests/owner-check.sh --recheck
```

This starts a disposable app with one entry named **owner-test**. A fixture prepares a remembered command for `/usr/bin/true` with synthetic input and verifies that the preview succeeds. Click **Forget Command** under the entry and authenticate. The script waits up to five minutes for a saved state of **Needs approval**, then verifies that both preview and execution need approval and silent decryption fails. The script exits and cleans up by itself. Expiry alone cannot pass this check. It covers the actual revocation UI only.

## Guided check

Use an Apple silicon Mac with the Secure Enclave, macOS 15 or later and the project’s Xcode toolchain. Quit any installed Keydish windows first. Use a private screen with sharing and recording off. Keep the terminal open until cleanup completes.

```sh
./Tests/owner-check.sh --interactive
```

The script requires a terminal and explicit confirmation. It prefers one local Apple Development identity, respecting `KEYDISH_SIGN_IDENTITY`. If no unique identity is available, it offers an ad hoc run. Record which you used. Repeat with the intended stable identity before release.

Each run creates a private temporary **Keydish Owner Check** bundle with a unique identifier. The app uses `KEYDISH_TESTS` and a fresh UUID for its Keychain service. The script launches the GUI directly and uses that same executable for CLI requests and cleanup. It installs nothing. Only the generated **owner-test** and **owner-sign** entries should appear in the **Owner Check** project. Stop with Control C if the window, entry names or request differ. Never enter a real credential, authorize an unrelated request or launch the temporary app yourself.

### What to verify

1. **Consent.** Check that the request names `/usr/bin/true`, the test folder and standard input from `owner-test`. Deny once, then choose one-time approval and cancel the macOS authentication panel. The script expects both to be denied. Authenticate once on the next request. A second request must still need approval.
2. **Remember and revoke.** Remember the command for up to 15 minutes. Look for the active state and remaining time. The script repeats it from the same shell, changes an argument and tries the original request from a different parent. Only the first repeat should be allowed. Inspect the executable, folder and parent in Permissions. Choose **Forget Command** and authenticate. The script verifies the saved state automatically. On the next prompt, remember again. Use **Replace → Generate** on the test entry and save. Both forgetting and replacing must restore the approval requirement.
3. **Reveal.** Cancel authentication and confirm the value stays hidden. Authenticate and keep the window focused until the value hides after 15 seconds. Repeat and switch to another application immediately. On return the value must still be hidden. Reveal again, put the Mac to sleep while the value is visible, then wake and unlock. Confirm it remains hidden. Repeat with screen lock. Do not record the value.

   **Copy.** This step replaces your clipboard. Use only the disposable entry. With the value hidden, click the overlapping pages and cancel authentication. Verify the clipboard is unchanged. Click the name and authenticate. A checkmark should appear without showing the secret. Verify the clipboard clears after 15 seconds. Repeat and copy unrelated text before the timer ends. The unrelated text should remain. Check that setting Reveal and copy to Never also disables the copy button. Restore the previous permissions for the remaining checks.
4. **Expiry.** Choose `timer` to check a full 15-minute grant. Keep the script running and let the timer expire without changing permissions or adjusting the clock. The app should indicate expiration and the identical command must need approval again. Choosing `skip` leaves this check pending.
5. **Signing.** Inspect the signing key in Permissions. It must have no unattended signing or private-key reveal option. Deny the first signature. For the next request, compare the displayed SHA-256 digest to the digest of the synthetic message printed by the script. Approve only if they match. The fixture verifies the signature against the original message and public key. Repeating the same request without a prompt must still require approval.
6. **Entry repair.** The script makes just the test entry’s index unreadable. Verify the signing key remains available. Choose **Review → Repair**, cancel once and confirm the damaged entry stays blocked. Repeat and authenticate. Verify that the original rules return and the CLI requires fresh approval.
7. **Settings recovery.** The test fixture removes only the disposable settings record. The CLI must now block access. Switch back to the test app, cancel **Recover Permissions** once, and verify the recovery screen remains. Authenticate on the second attempt. Both entries must remain and command access must be paused. Review **Settings** without changing anything, then choose **Resume Access**. The script checks public key continuity, blocked creation and import, and the restored approval requirement.
8. **Hardware coverage.** Repeat on a Mac where Touch ID is unavailable, using a separate test account or suitable hardware. Check that newly created entries offer Mac authentication and complete the same steps. If a previously configured Touch ID only rule is temporarily unavailable, it must deny access without silently accepting a password. Never change enrolled fingerprints on a machine holding real protected entries to simulate this. Mark unavailable hardware scenarios pending.

### Cleanup and evidence

Normal exit and Control C stop the test window, clear both UUID-scoped Keychain services through the fixture, and remove the temporary build. Check for the cleanup confirmation. If the fixture cannot verify deletion, the script retains its directory and prints a retry command restricted to the same test UUID. Run it from the same account before removing that temporary directory. A forced termination or power loss can leave test records behind.

Keep one record per Mac and build. Include the source revision, any local changes, build number, macOS version, hardware class, signature type, authentication method, date and tester. Mark each step passed, failed or pending. Include the exact failing step and observed status. Omit personal paths, identifiers, screenshots of secrets and authentication details.
