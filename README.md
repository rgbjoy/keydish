# Agent Vault

Agent Vault is a SwiftUI app and command-line tool for sharing credentials with local agents on macOS. Both use the same Swift executable and the Mac’s Keychain. There’s no background service or network listener.

Open **Agent Vault** in your Applications folder or type `agent-vault` in Terminal. To run it from source, see [Local build](#local-build).

## Add a credential

1. Click **Add Secret**. Choose **Secret** for a token or private key, or **Login** for a username and password.
2. Pick a name like `project.deploy`. Local agents can list names and entry types. Keep private information out of names.
3. Enter the value or use **Import File** for a UTF-8 text file up to 12 KiB. Import leaves the original in place. Click **Save**.

**Reveal** requires a fresh [Touch ID check](https://developer.apple.com/documentation/localauthentication/lapolicy/deviceownerauthenticationwithbiometrics). The app hides values after 15 seconds and when the window loses focus. If Touch ID is unavailable, Reveal stays locked. Use the row menu to replace or remove a credential. Removing an entry leaves the credential active at its issuer.

## Let a local agent use a secret

Ask the agent to use the entry by name for a particular task. For example, “Use project.deploy for this project's status check.” The [Agent Vault skill](skills/agent-vault/SKILL.md) explains the commands and how to handle private input. A new session may be needed to load the skill. Local agents need access to the executable and your login keychain.

```sh
agent-vault doctor
agent-vault list
agent-vault has project.deploy
agent-vault --help
```

For a trusted program that accepts a secret through standard input, run `agent-vault run --stdin project.deploy -- /path/to/program`. To set a variable for that program, use `agent-vault run --env API_TOKEN=project.deploy -- /path/to/program`. A login also accepts `--user USERNAME=project.login`. Input preserves whitespace, including newlines. A child program may pass environment variables to its descendants.

## Security and scope

- This Mac uses the [local file-based login Keychain](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains) for the service `com.rgbjoy.agent-vault.v1`. Username and value are stored together as the protected item data. The app does not enable iCloud sync.
- All entries permit unattended use. **Any process that can run the tool as you can pass a secret to a command it controls.** Touch ID protects the app's display. It cannot stop a command from saving or transmitting a secret. Use narrowly scoped, revocable credentials with trusted software and prefer standard input. Keep primary passwords and recovery material in your personal password manager.
- The CLI has no raw output command. It masks literal credential values in the wrapped program’s standard output and error streams. Encoded, partial, transformed, or separately logged values can still escape. Avoid debug logging, untrusted project code, and shells that expand secrets into arguments.
- This app is separate from T3 Code’s temporary secret files. Enter values directly in the app to avoid creating a T3 secret file.
- Keep a separate recovery copy of any irreplaceable key. A locked keychain or a changed executable signature can prevent unattended access. The CLI fails if Keychain requires approval.

## Local build

The source targets Apple silicon and macOS 15 or later. Install Xcode and run these commands from the project root to build, test and open the local app.

```sh
./build.sh
python3 Tests/integration.py "$PWD/build/Agent Vault.app/Contents/MacOS/agent-vault"
open "$PWD/build/Agent Vault.app"
```

The build script signs the app locally and leaves any installed copy untouched. Keep the original executable available if replacing it. Keychain may require approval for a new build.

Run `python3 Tests/integration.py "$HOME/.local/bin/agent-vault"` to test the installed command. The suite creates and removes uniquely named synthetic entries. The app itself has no Python dependency.
