# Keydish

Local secrets for AI agents. Keydish is a native SwiftUI app and command-line tool for sharing credentials with trusted programs on a Mac. Add a secret once. Let agents ask for it by name, run a command with it once, or use it within limits you choose. The app uses the local login Keychain. It has no account, server, background listener or network proxy.

Keydish runs on Apple silicon Macs with macOS 15 or later. See the [product notes](PRODUCT.md) for comparisons with other tools and release plans.

**Developer preview.** The code has not had an independent security audit. An authorized program receives the actual credential and can save or transmit it. Start with disposable test data and read [what the controls protect](#what-the-controls-protect) before granting access.

## Build and install

Install Xcode and Python 3, then clone the repository and build the app locally.

```sh
git clone https://github.com/rgbjoy/keydish.git
cd keydish
./build.sh
./Tests/test.sh
./install.sh
open "$HOME/Applications/Keydish.app"
```

The build script compiles and signs a local app in `build/`. The tests compile a separate command using a disposable Keychain service. Only the test suite needs Python. The installer copies the app to your Applications folder and links `~/.local/bin/keydish`. Add that directory to your PATH if needed. Point agents at the [shared skill](skills/keydish/SKILL.md) or copy its folder to the agent's skills directory.

The installer refuses to overwrite Keydish or an unrelated command. A new locally signed binary may need Keychain approval.

### Coming from Agent Vault

Keydish uses a separate Keychain service. Your previous credentials and rules stay with the old app. Keep that app until you have recreated and verified the entries you need. Review **Defaults** in Keydish before adding credentials. The installer does not copy secrets or permissions.

For the empty 1.0.0 prototype only, quit the old app and use `./install.sh --upgrade-empty-v1`. The installer checks the version and entry count and archives the prototype under `~/.local/share/keydish/backups`.

## Choose the access each secret needs

Click **Add Secret**. Use **Login** for a username and password, or **Secret** for a token or key. A name such as `project.deploy` is metadata. Keep private details out of names. Import accepts UTF-8 files up to 12 KiB and leaves the original in place.

| Agent access | What happens |
| --- | --- |
| App only | Commands cannot list, use, replace or remove this entry. |
| Ask every time | Review the requested program, folder, arguments and bindings, then authenticate for that launch. This is the fresh-install default. |
| One run | The first eligible launch spends the grant, even if the program fails. Reauthorize it in the app. |
| Time limit | Allow launches for 5 or 15 minutes, 1 hour, 8 hours or 24 hours. The timer starts when saved. |
| Unattended | Allow any matching launch without a prompt. Any process running as you can invoke the tool. |

Open **More Permissions** when adding an entry or click the access label beside an existing entry. **Defaults** sets rules for future entries and controls whether commands can create new ones. **Pause Agents** blocks new credential requests in Keydish. Resuming requires owner authentication. Pausing and expiry cannot recall a credential already handed to a running program.

- **Delivery** can limit use to standard input, environment variables, or just the username for a login. You can disable username sharing independently. Hiding an entry from listings still allows requests by its exact name.
- **Executable** checks the resolved path and a SHA-256 fingerprint. After updating a program, select the new executable again. **Working folder** checks the real current directory and allows subfolders.
- **Replace** and **Remove** are separate command permissions. Both start at Never. You can require Touch ID, accept Mac authentication, or allow the operation without approval. These permissions are independent of use counts, expiry and program limits. App only overrides them.
- **Reveal** can require Touch ID only, accept Mac authentication, or stay off. Mac authentication permits the Mac password or other supported unlock methods. The app hides the displayed value after 15 seconds or on loss of focus. Saved rule changes require owner authentication. Only choose Touch ID only on a Mac with usable Touch ID.

## Check a command before it runs

```sh
keydish doctor
keydish list
keydish has project.deploy
keydish permissions project.deploy
keydish check --stdin project.deploy -- /path/to/trusted-tool
keydish run --stdin project.deploy -- /path/to/trusted-tool
keydish run --env API_TOKEN=project.deploy -- /path/to/trusted-tool
keydish run --user LOGIN=project.login --env PASSWORD=project.login -- /path/to/trusted-tool
```

Substitute an actual executable. Prefer standard input where supported. `check` evaluates the request without launching, prompting, or using up a grant. Multiple credentials must all pass. The strictest required authentication applies. The tool checks the latest rules again after approval. Review times out after 90 seconds. Authentication has a 60 second limit.

For scripts, put `--no-prompt` before the subcommand. Status 4 means unavailable, 5 means blocked, and 6 means approval is needed. Once launched, the child program supplies the exit status. Secret input preserves whitespace and newlines. Run `keydish --help` for storage and rotation commands.

## What the controls protect

The app and CLI share one executable. The protected Keychain payload contains the credential, permission record and revision. The CLI checks those against the metadata before delivering a value. The application never enables iCloud sync.

**A permitted program receives the real credential.** It can copy, transmit or log it. Output filtering masks exact supplied strings in standard output and error. It cannot reliably mask transformed or partial data. Environment variables can reach descendants. The app cannot verify whether a human, Codex or another process started a command. A project folder or executable check does not sandbox the process, pin scripts, constrain arguments, or limit the remote account's privileges. Avoid untrusted programs, shells, hooks and writable tools. Use a narrowly scoped, revocable token. Keep personal account passwords and recovery keys in a personal password manager.

The app enforces these rules within its own interface and CLI. It cannot prevent a user with sufficient Keychain access from managing items separately. Deleting a local entry does not revoke the provider's credential. Preserve a secure recovery copy of irreplaceable keys.

## Contributing

Bug reports and pull requests are welcome. Include your macOS version and steps to reproduce the issue with fictional data. For code changes, run `./build.sh` and `./Tests/test.sh` and describe any manual checks in your pull request.

If a bug could expose a credential or bypass a permission, follow the [private reporting instructions](SECURITY.md).

## License

Keydish is available under the [MIT License](LICENSE).
