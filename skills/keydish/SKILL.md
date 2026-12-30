---
name: keydish
description: Generate offline project secrets or signing keys, sign data locally, and use or store authorized credentials in this Mac’s Keychain. Skip services already connected through a working session.
---

# Keydish

Use `~/.local/bin/keydish` on this Mac. Run from the intended project. `keydish doctor` shows the scope, normally the closest Git root or the current directory outside Git. No server or project secrets file is needed.

Check `keydish has NAME` before asking for or creating a value. Exit 4 means missing or private. Use `keydish list` only to locate an entry. Use `--global` before the subcommand for an explicitly shared credential. Check that scope too before requesting a shared value. Never switch projects or scopes to work around a denial.

## Generate locally

For an authorized new app secret, use `keydish generate session-secret`. Keydish generates 32 random bytes locally and stores the Base64 value directly. It only confirms the name. Run `keydish has session-secret` to verify. Keep labels nonsecret. Entries are tied to this Mac. Changing enrolled fingerprints can permanently lock Touch ID protected data. A matching name is not proof that an entry is trusted. Never overwrite an existing entry implicitly.

For an authorized Ed25519 signature, use a dedicated signing key. Create one with `keydish generate release --signing` only if requested. Use `keydish public-key release` for the public key and `keydish sign release --stdin < manifest.json` for a signature over the exact file. Confirm the intended file and purpose. Each signature requires fresh owner approval. If an older key needs review, stop and let the owner review its permissions in the app. Keydish provides no private-key export command. Provider credentials must come from the provider.

## Use an entry

Pass only the needed fields to a trusted command for the requested task. Verify the target executable, arguments, project code, hooks and destination. Local commands receive the real value and can transmit it. Prefer standard input. All modes use a minimal environment. Caller input and unbound environment variables are not forwarded. Never put values into arguments to work around this.

```sh
keydish permissions NAME
keydish check --stdin NAME -- /absolute/path/to/tool ARGS
keydish run --stdin NAME -- /absolute/path/to/tool ARGS
keydish run --env API_TOKEN=NAME -- /absolute/path/to/tool ARGS
keydish --global run --user LOGIN=NAME --env PASSWORD=NAME -- /absolute/path/to/tool ARGS
```

Use `check` with the exact `run` arguments for a preview. Never spend a one-run grant on a dummy command. With Trusted command, the owner can approve once or remember an exact invocation. In Keydish 4.1 the same direct parent process can repeat the exact request for up to 15 minutes. A new shell can require another approval. One run, Time limit and Unattended can be used by any matching process running as this user. Do not suggest remembering a shell or a command running untrusted code.

For automation use `keydish --no-prompt run …`. Before launch, status 5 means blocked and 6 requires the owner's review in the native dialog. Respect denials, pauses, limits and expired grants. If permissions need recovery, stop and let the owner recover them in the Mac app. Never approve for the owner. After launch the child supplies the exit code.

## Store or rotate

Never print, extract, encode, log or put secrets in prompts, arguments, project files or commits. Redaction only masks exact strings. For human viewing use the app’s Touch ID protected Reveal button when available.

Use the host’s private input flow for an authorized reusable value. In T3 Code use `request_secret` with `delivery: "file"`, one field per value. Pass only the returned paths. Never read the contents into the conversation. Outside T3, the user can enter the value in Keydish. Never store one-time codes.

```sh
keydish add NAME --stdin < "$private_file"
keydish add NAME --stdin --user-file "$user_file" < "$password_file"
keydish has NAME
```

Permissions for generation, import, use, reveal, replacement and removal are independent. Use `replace` only for requested rotation and `remove NAME --confirm` only for explicit deletion. Replacing a value or username clears remembered approval. Check the command again after rotation. Keep existing items if saving fails. Use scoped, revocable tokens and keep personal passwords and recovery codes in a personal password manager.
