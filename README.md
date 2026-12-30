# Keydish

**Project secrets, offline on your Mac.** Generate a key, approve a command or sign a file. Keydish stores encrypted entries in your Mac’s Keychain. Your vault needs no account, network connection or activation.

Keydish is a developer preview for Apple silicon Macs running macOS 15 or later. It needs the Secure Enclave. Start with disposable data. Read [what the controls protect](#what-the-controls-protect) before relying on it.

## Source and official downloads

The full Mac app and CLI are [MIT licensed](LICENSE). Build them for free with `./build.sh`. By default this build omits Sparkle and does not check for updates.

The [official Mac build](https://keydish.app) is a **$19 one-time purchase** that includes the Developer ID signed, notarized app and all 1.x updates. [Download Keydish](https://keydish.app/download) with the Purchase Code from your email. You can find the [source for each release](https://github.com/rgbjoy/keydish/tags) on GitHub.

If you already use a locally signed copy, keep it available and read the [recovery guide](docs/RECOVERY.md) before switching.

## Menu bar and updates

Closing the window hides revealed values, cancels pending reveals and clears Keydish’s own clipboard item. Click the key in the macOS menu bar and choose **Open Keydish** or **Quit Keydish**. Closing the window leaves command permissions unchanged. To block new requests and end remembered approvals, use **Pause Access**.

The menu bar key and matching vault row briefly turn blue when a command starts with a key, a signature is made or a secret is revealed or copied. Use **Pause Access** directly in the menu bar, even with the window closed. **Resume Access** requires authentication.

Click the gear or press **⌘,** to open **Settings**. You can disable the menu bar highlight or opt into Mac notifications when a command uses keys without prompting. Keydish must be running to show these alerts. Notifications omit key names, project paths and programs.

In the official app, choose **Keydish → Purchase Code…** and paste the code from your email. Open **Settings → Updates** to check manually or turn **Automatically Check for Updates** on or off. You can also find these controls under the key icon in the menu bar. On the second launch, Sparkle offers automatic checks and optional automatic installation.

The default source build omits those controls. A local Apple Development build with the buyer feed enabled can check for new versions. It cannot install official updates or save a purchase code. Rebuild with your original identity to retain vault access.

An update check requests public signed release metadata from `https://keydish.app/appcast.xml`. Downloads use a separate login Keychain item and send the code to the versioned download route over HTTPS. Vault contents and commands are never part of these requests. The CLI does not start the updater. See the [distribution guide](docs/RELEASE.md) before changing signing channels.

## Start in a project

```sh
keydish generate session-secret
keydish list
keydish check --stdin session-secret -- /path/to/trusted-tool
keydish run --stdin session-secret -- /path/to/trusted-tool
```

Use a real executable you trust. Generation stores 32 random bytes as Base64 and returns only a confirmation. The app also offers **Add Secret → Generate**, **Login** and **Signing Key**. Select **Choose Project** to associate an entry with a folder. The Mac editor starts in **Global** until you choose a project.

The CLI automatically uses the nearest folder containing a `.git` directory or file. Outside Git, it uses the exact current folder. Run `keydish doctor` to see the scope. Names are independent between projects. Use `keydish --global list` for shared entries. There is no fallback to global credentials. Renames, moves and fresh checkouts can change the project identity. The app still shows the original entries.

## Organize keys

Expand or collapse each project in the vault. Searching names or projects expands matching groups. Use an entry’s **•••** menu for these actions.

- **Copy Key Name** copies the name for use in commands. Clicking the name itself copies the value according to its reveal rules.
- **Rename** changes the name a command must use. **Move to Project** moves a key to a different project or Global. To reconnect a project after a folder move, choose the new folder. Adjust any working folder restriction separately in Permissions. Update scripts that used the old name or location.
- **Notes & Reminder** stores a short note visible without unlocking. Keep secrets out of notes. Choose a rotation date to mark a key in **Rotation due** and schedule a local reminder at 9 AM if notifications are allowed. Rotate the credential at its provider and use **Replace** to update Keydish. Set or clear the next date yourself.

Renaming, moving and saving details require owner authentication. They forget the remembered command, preserve deadlines and spent uses, and keep the original key material. A name already in use at the destination blocks the change.

For existing values, use the app or direct private input. Keep credentials out of arguments, chat and project files.

```sh
keydish add deploy-token --stdin < "$private_file"
keydish permissions deploy-token
keydish run --env API_TOKEN=deploy-token -- /path/to/trusted-tool
keydish --global run --user LOGIN=account --env PASSWORD=account -- /path/to/trusted-tool
```

## Approvals

Project secrets start in **Trusted command** mode. Approve once or choose **Remember & Run**. For up to 15 minutes, the same direct parent process can repeat the exact executable, arguments, project, working directory and bindings. Repeats never extend the deadline. Closing that shell, switching to a new parent, changing the command, or reaching the deadline requires approval again. A tool that starts a new shell for each request may need approval each time. If Keydish cannot identify a live parent, only one-time approval is available.

The **Remembered** filter shows saved commands, including ended approvals. Open the entry's permissions to inspect the program, folder, parent PID, argument and variable counts, input method and cutoff. Argument contents are omitted. Choose **Forget Command** on the entry and authenticate. Keydish checks the saved permissions before showing **Needs approval**. No separate save is needed. Each entry remembers one command. Replacing a value or username forgets it too. Existing time limits and spent uses stay in effect.

Choose **Automatic access** to review keys with an active remembered command, an unspent run, a running timer or unattended access. Program and folder limits still apply. **Revoke All** asks for authentication and covers all projects, including keys hidden by search. It forgets active remembered commands and switches other active automatic entries to **App only**. It leaves defaults and running programs alone. If a change fails, check the remaining entries. Successful revocations stay in effect.

Every mode starts with a minimal environment. Only explicit bindings are added. The program gets closed standard input unless you select a secret for it. Prefer standard input when possible.

Global entries ask every time by default. Signing always needs owner approval. **Settings** controls project and global access independently, plus separate permissions to generate keys and store supplied values. New entries require approval to replace or remove. **Reveal and copy** uses Touch ID on supported Macs. Choose Mac authentication or disable both actions per entry.

Click an entry name or the overlapping pages icon to copy its secret or password without showing it. For a signing key this copies only the public key. **Reveal** shows a value for 15 seconds or until focus changes. While it is visible, click the username or value to copy that field.

Keydish marks copies as confidential and temporary, requests a local Mac clipboard and clears its own copy after 15 seconds or on normal quit. Copying something else first leaves the new clipboard contents intact. Other apps can read or retain clipboard data, and a forced quit can prevent cleanup. Prefer direct delivery to a trusted command for sensitive work.

| Other modes | Behavior |
| --- | --- |
| App only | Only the owner can unlock this entry in Keydish. The CLI cannot use it. |
| Ask every time | Review and authenticate each request. |
| One run | Spend the grant on the next eligible request, even if launch fails. |
| Time limit | Allow matching requests for 5 or 15 minutes, 1, 8 or 24 hours. |
| Unattended | Allow matching requests without approval. Any process running as you can make a request. |

One run, Time limit and Unattended are available to any process running as you within the configured rules. Limit the executable and working folder. Use Ask every time if you need to review each set of arguments.

**Pause Access** blocks new requests from agents, scripts and Terminal. Running commands and timers continue. Choose **Resume Access** and authenticate to allow new requests. Pausing, resuming, recovering permissions or saving permission changes in Settings ends all remembered approvals. Other permissions stay in place. Missing or unreadable global permissions block all agent access. **Recover Permissions** requires owner authentication, preserves entries and leaves command access paused. Review **Settings** before resuming. Import and generation stay disabled until you enable them.

**Blocked entries** stay isolated. Choose **Review → Repair** and authenticate to restore permissions from a verifiable protected copy. Repair does not reset grants. See [recovery and changing Macs](docs/RECOVERY.md) before relying on a credential.

**Activity** shows up to 50 recent events including settings, pause and permission changes. “Launched” means a tool started. History omits values, arguments, input and output. Use nonsecret labels. The short project ID distinguishes same-named folders. This is a best-effort history.

Search Activity by program, project, key name or result. Search for **automatic** to see launches without a prompt. Choose **View Activity** on a key or click its last use to see matching events. The last use comes from the retained history. New events follow the key through renames and moves. Older launches without a stable key ID remain in the main history.

For automation put `--no-prompt` before the command. Status 4 means unavailable, 5 blocked and 6 approval required. After launch the program supplies the exit status. `check` previews without launching or spending a grant. Run `keydish --help` for more commands.

## Sign without sharing the key

```sh
keydish generate release --signing
keydish public-key release
keydish sign release --stdin < manifest.json
```

Keydish creates an Ed25519 signing key and signs the exact input bytes locally, up to 1 MiB. Public keys and signatures use Base64. Review the project, input size and SHA-256 digest before approving. The public key is available without opening the private key. Keydish has no command to export private signing keys. The software Ed25519 key is decrypted in Keydish memory during signing. Deleting it is permanent. These signatures do not replace Apple Developer signing or provider-issued tokens.

## What the controls protect

- Your Mac’s Secure Enclave protects the key used to decrypt each value. **App only**, **Ask every time** and unapproved **Trusted command** entries require owner authentication to open. If Touch ID is the storage rule, changing enrolled fingerprints can permanently lock that value. Keys are tied to this Mac. Keep a separate recovery method.
- Remembered commands, unspent grants, timed access and unattended access permit decryption without a fingerprint. Keydish enforces expiry and scope. An expired grant can still have a device key without a presence requirement until the entry is saved again. Spending a one-run grant reseals the value under owner authentication before launch. Reveal and copy always follow their own rule.
- Keydish itself works offline. **A program launched with a secret receives the real value** and can save or send it. Output filtering masks exact values on standard output and error. It cannot reliably catch transformed or partial data. Environment variables can reach child processes.
- Projects separate names and approvals. A process running as you can change folders. The parent check uses the process ID and start time. Several agents may share a parent. Keydish cannot identify the individual agent. Trusting an invocation does not pin a script, its dependencies, hooks or project files. Avoid remembering shells or tools that run untrusted code.
- Use narrowly scoped, revocable credentials. Pause, expiry and deletion cannot recall secrets already delivered. Deleting a local copy does not revoke the provider's credential. Keychain access outside the app is governed by macOS.

## Build and install

Build with Xcode 26 or later. Only tests need Python 3. By default the build and installer use a single Apple Development identity already on this Mac. With multiple certificates, set `KEYDISH_SIGN_IDENTITY` to the local signing certificate fingerprint for both commands. To try a disposable build without a certificate, run `KEYDISH_SIGN_IDENTITY=- ./build.sh` and open the app from `build`. The installer requires a stable Apple signing identity.

```sh
git clone https://github.com/rgbjoy/keydish.git
cd keydish
./build.sh
./Tests/test.sh
./Tests/upgrade.sh
./Tests/installer.sh
./Tests/owner-check.sh --self-check
./Tests/owner-check.sh --signed-check
./Tests/owner-check.sh --window-check
./install.sh
open "$HOME/Applications/Keydish.app"
```

The installer links `~/.local/bin/keydish`. Add that folder to PATH and point agents at the [shared skill](skills/keydish/SKILL.md). The tests use a unique disposable Keychain service. To exercise the tests offline on macOS, run `sandbox-exec -p '(version 1)(allow default)(deny network*)' ./Tests/test.sh`.

**Upgrading a local build.** Quit Keydish. Use `./install.sh --upgrade` for a newer local build signed with the same certificate. The installer archives the previous app and attempts rollback on failure. Avoid running two builds at once because each enforces its own policies. Read the [recovery guide](docs/RECOVERY.md) before switching Macs or signing identities.

**Verification.** Run `./Tests/upgrade.sh /path/to/trusted-previous-source` to compare two versions in both directions using disposable data. Without an argument it tests two builds of this version. The [guided owner check](docs/OWNER-CHECK.md) covers actual prompts and recovery. See the [distribution guide](docs/RELEASE.md) for testing and installing a notarized package. A locally signed preview has no public notarization or independent security certification.

## Contributing

Use fictional data in reports. Run the build and tests before submitting changes. Follow the [private reporting instructions](SECURITY.md) for security issues. See the [product notes](PRODUCT.md) for background.

Keydish is available under the [MIT License](LICENSE).
