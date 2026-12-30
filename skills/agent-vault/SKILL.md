---
name: agent-vault
description: Store or rotate a reusable local secret on this Mac, or use an existing Agent Vault login, token or key for an authorized command. Skip this for services already connected through a working session or integration.
---

# Agent Vault

Use `~/.local/bin/agent-vault` on this Mac. Check `agent-vault has NAME` first (exit 4 means absent). Use `agent-vault list` only if you need to locate an entry. Names and types are visible. Pick nonsecret lowercase labels like `project.service`.

## Use a saved entry

Pass only the needed fields to a trusted command for the user's requested task. Check the actual executable, destination, scripts and hooks before giving them credentials. An entry does not grant permission for additional actions.

- Prefer standard input for a tool that accepts the secret there. Use `agent-vault run --stdin NAME -- /absolute/path/to/tool ARGS`.
- For an environment variable, use `agent-vault run --env API_TOKEN=NAME -- /absolute/path/to/tool ARGS`.
- For a login, use `agent-vault run --user LOGIN=NAME --env PASSWORD=NAME -- /absolute/path/to/tool ARGS`. You can combine several bindings.

Never print, extract, encode, log or put secrets in command arguments, prompts, code, environment files or commits. Avoid debug output. Output filtering only masks exact values. If the user wants to see a credential, have them use Reveal in the Mac app with Touch ID.

## Store or change a credential

Save only reusable credentials the user wants shared across local agents. Other programs running as this user can invoke the command. Prefer scoped, revocable tokens for automation. Recommend keeping main account passwords and recovery codes in a personal password manager. Never persist a one-time code.

Use the host's private input flow. In T3 Code use `request_secret` with `delivery: "file"` for a needed new value, one field per value. Pass only the returned file paths to the command. Never read the contents into the conversation. Outside T3, the user can enter values directly in Agent Vault on this Mac.

```sh
agent-vault add NAME --stdin < "$private_file"
agent-vault add NAME --stdin --user-file "$user_file" < "$password_file"
agent-vault has NAME
```

Input is exact UTF-8 including newlines. Use `replace` for a requested rotation. It preserves the username by default. Use `remove NAME --confirm` only for explicit deletion. Keep the existing item if saving fails. Verify with `has` or the intended operation, without displaying the credential.
