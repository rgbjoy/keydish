# Keydish distribution

These steps describe how to prepare and test the official buyer download. The scripts do not publish anything. A local Apple Development build is for its owner.

## Prepare the candidate

Start from a clean checkout of the intended release commit. Increment both the marketing version and build number on each release. Confirm that the signing team in [signing.sh](../signing.sh) matches the publisher's Apple Developer membership. Run the tests before choosing one of the signing methods below. The installer tests use a signed mock client, a temporary home and a unique test Keychain service.

```sh
./Tests/test.sh
./Tests/upgrade.sh
./Tests/installer.sh
./Tests/owner-check.sh --signed-check
./Tests/owner-check.sh --window-check
```

## Update signing

`./release.sh` configures the official buyer channel at `https://keydish.app/appcast.xml`. The normal source build stays offline. To compile the updater with your own Apple Development identity without submitting anything, run the following command.

```sh
KEYDISH_UPDATES=1 KEYDISH_UPDATE_ORIGIN=https://keydish.app KEYDISH_UPDATE_ACCESS=buyers ./build.sh
```

This local build supports manual checks and optional scheduled checks. The buyer updater checks the running app’s signature before reading a receipt or proceeding with an update. Only the Developer ID build can install official releases. Keep using your original certificate for local upgrades.

Update builds download the official Sparkle 2.11.2 binary package once, check its pinned SHA-256 on each build and sign the nested components before signing the app. The public verification key lives in [update-config.sh](../update-config.sh). The publisher's private Sparkle signing key lives in the login Keychain under account `keydish`. Back it up securely before publishing. Keep any backup outside source control and the website. Losing this key can strand existing installations. See [Sparkle's signing guidance](https://sparkle-project.org/documentation/).

## Xcode cloud signing

This is the path used for the RGBJOY LLC build of Keydish 4.1.0 (7). Sign in to the business team in Xcode. You need a local Apple Development identity for this team and access to its [cloud-managed Developer ID certificate](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/). The Developer ID private key stays with Apple. Xcode handles authentication.

1. Run `./release.sh --cloud-prepare`. Xcode contacts Apple for signing. The script verifies the timestamped preview in `build/cloud/Keydish-VERSION-BUILD/export`. It creates an Xcode archive beside that folder. Preserve both until distribution is complete.
2. Only when authorized to send the app to Apple, run `./release.sh --cloud-submit-to-apple` once. This requests notarization for direct Mac distribution. It does not publish the app or create a store listing.
3. Run `./release.sh --cloud-package`. If Apple reports that the archive is processing, wait and repeat just this command. It exports the accepted app with its ticket, compares the signed code hash against the preview and verifies the final ZIP. Review `Keydish.xcarchive/Submissions/*/notarization-log.json` for issues. Keep the archive and signing logs private.

## Local Developer ID signing

Use this alternative if the Developer ID Application certificate and private key are installed on this Mac. If more than one matches, set `KEYDISH_RELEASE_IDENTITY` to the desired certificate fingerprint. The local check cannot determine cloud signing access.

```sh
./release.sh --check
./release.sh --prepare
```

The release check looks for signing and notarization tools and a suitable local identity. Preparation obtains a secure timestamp from Apple and writes the signed app to `build/candidate/Keydish.app`. Keep this candidate unchanged through packaging. Neither step sends the app to Apple.

Only when authorized, upload the signed ZIP to Apple. Use the **name** of an existing notarytool Keychain profile in place of `PROFILE`. Keep passwords, tokens and private keys out of shell arguments, logs and the repository.

```sh
./release.sh --submit-to-apple PROFILE
```

Wait for acceptance and review the log with `xcrun notarytool log SUBMISSION_ID --keychain-profile PROFILE`. If the request is interrupted, check the submission history before retrying. See [Apple's notarization workflow](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

```sh
./release.sh --package
```

## Verify the package

Both methods validate the signature, stapled ticket and Gatekeeper assessment, then repeat those checks on the extracted ZIP. The resulting `build/release/Keydish-VERSION-BUILD.zip` contains only the app, including the MIT and Sparkle licenses. The companion `.sha256` detects transfer errors. See [Apple's guide to packaging Mac software](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution).

Packaging also signs the exact final ZIP and its companion `.appcast.xml` using Sparkle. To include optional plain-text notes, run `./scripts/sign-update.sh build/release/Keydish-VERSION-BUILD.zip notes.txt` before publishing. Never repackage the ZIP or edit the signed XML. Upload the pair together through the private site's Releases tab. The public feed contains metadata and a versioned URL. A buyer code is required to retrieve the ZIP. Do not attach buyer downloads to a public GitHub release. Publish matching source independently with its license intact.

The public release sequence starts at 1.0.0 (build 9) after preview 4.2.0 (build 8). Increment the build number for every release. Sparkle orders updates by build number. Keep the bundle identifier, Keychain service, public signing key and purchase code account unchanged.

The 4.1.0 build has no updater. Moving to the first update-enabled build requires a manual install. After that, test a full update between two official signed builds on a separate test Mac. Confirm the feed and download signatures, missing and revoked code handling, a successful update, the CLI shortcut and credentials after relaunch. Keep local development and official signing channels separate and follow the [transition guide](RECOVERY.md) for a populated vault.

Before publishing, test a downloaded copy with quarantine intact on a separate test Mac or user account. Exercise first launch, the [owner checks](OWNER-CHECK.md), an upgrade from the previous public release and recovery using disposable entries. Include a Mac without enrolled Touch ID. Record OS versions, build numbers, signer, test results and unresolved failures. Test a renewed Developer ID certificate against the previous public signer before relying on continuity.

## Install an extracted public app

Run the installer from trusted Keydish source. Quit the installed app first. Choose the first command for a new install or the second for a newer official build.

```sh
./install.sh --prebuilt "$HOME/Downloads/Keydish.app"
./install.sh --prebuilt "$HOME/Downloads/Keydish.app" --upgrade
```

The public path needs no personal signing identity. It verifies the bundle ID, hardened runtime, timestamp, notarization, Gatekeeper and the Developer ID signer for the pinned team. A renewed certificate for the same team can satisfy the [Developer ID requirement](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements). Local source upgrades still require the same Apple Development certificate. The installer refuses to switch signing channels in place.

The installer backs up the previous app under `~/.local/share/keydish/backups`. That backup contains no credential recovery data. If a process is interrupted, inspect the installed version and backup before retrying. Remove an empty `.keydish-install.lock` in the destination Applications directory only after confirming no installer is running.

For an empty Keydish 2 or 3 install, use `--upgrade-empty-v2` or `--upgrade-empty-v3` instead of `--upgrade`. The original Agent Vault 1.0.0 uses `--upgrade-empty-v1`. These checks need Swift and refuse replacement if previous entries or settings exist or cannot be checked. Agent Vault 2 has a separate service and no automatic migration. Keep any populated older client available until you have verified provider recovery or replacement credentials.
