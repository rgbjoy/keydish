#!/bin/bash
# Install a local build without replacing a previous Keychain client.
set -euo pipefail
cd "$(dirname "$0")"
umask 077
source_app="$PWD/build/Keydish.app"
installed="$HOME/Applications/Keydish.app"
command_path="$HOME/.local/bin/keydish"
exe="$installed/Contents/MacOS/keydish"
fail() { printf '%s\n' "$*" >&2; exit 1; }
[[ -x "$source_app/Contents/MacOS/keydish" ]] || fail 'Run ./build.sh first.'
/usr/bin/codesign --verify --strict "$source_app"
[[ $# -eq 0 || ( $# -eq 1 && "$1" == "--upgrade-empty-v1" ) ]] || fail 'Usage: ./install.sh [--upgrade-empty-v1]'
[[ ! -e "$installed" && ! -L "$installed" ]] || fail 'Keydish is already installed. No files changed.'
if [[ -L "$command_path" ]]; then
    [[ "$(readlink "$command_path")" == "$exe" ]] || fail 'A different keydish shortcut already exists.'
elif [[ -e "$command_path" ]]; then
    fail 'A different keydish command already exists.'
fi
existing="$(command -v keydish || true)"
[[ -z "$existing" || "$existing" == "$command_path" ]] || fail 'Another keydish command is already on PATH.'
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
work="$(mktemp -d "$HOME/Applications/.keydish.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
/usr/bin/ditto "$source_app" "$work/new.app"
/usr/bin/codesign --verify --strict "$work/new.app"
backup=''
if [[ ${1:-} == "--upgrade-empty-v1" ]]; then
    # Only this historical build had a complete listing without hidden entries.
    legacy="$HOME/Applications/Agent Vault.app"
    old_exe="$legacy/Contents/MacOS/agent-vault"
    old_command="$HOME/.local/bin/agent-vault"
    plist="$legacy/Contents/Info.plist"
    [[ -d "$legacy" && ! -L "$legacy" &&
       "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" == com.rgbjoy.agent-vault &&
       "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" == 1.0.0 ]] || fail 'Expected Agent Vault 1.0.0.'
    /usr/bin/codesign --verify --strict "$legacy"
    if /usr/sbin/lsof -t "$old_exe" >/dev/null 2>&1; then fail 'Quit the old app first.'; fi
    names="$("$old_exe" list)" || fail 'Cannot verify the old Keychain. Leaving it untouched.'
    [[ -z "$names" ]] || fail 'The previous app contains entries. Keep that build available for migration.'
    mkdir -p "$HOME/.local/share/keydish/backups"
    backup="$(mktemp -d "$HOME/.local/share/keydish/backups/v1.XXXXXXXX")/Agent Vault.app"
    mv "$legacy" "$backup"
fi
if ! mv "$work/new.app" "$installed"; then
    if [[ -n "$backup" ]]; then mv "$backup" "$legacy"; fi
    fail 'Could not move the new application into place.'
fi
if [[ ! -L "$command_path" ]]; then ln -s "$exe" "$command_path"; fi
"$command_path" doctor
printf 'Installed %s\n' "$installed"
if [[ -n "$backup" ]]; then
    if [[ -L "$old_command" && "$(readlink "$old_command")" == "$old_exe" ]]; then unlink "$old_command"; fi
    printf 'Previous build saved at %s\n' "$backup"
fi
