#!/bin/bash
# Install a fresh local build. An existing installation requires an explicit,
# empty-v1 upgrade so a new signing identity never silently takes over a vault.
set -euo pipefail
cd "$(dirname "$0")"
umask 077
source_app="$PWD/build/Agent Vault.app"
installed="$HOME/Applications/Agent Vault.app"
command_path="$HOME/.local/bin/agent-vault"
exe="$installed/Contents/MacOS/agent-vault"
fail() { printf '%s\n' "$*" >&2; exit 1; }
[[ -x "$source_app/Contents/MacOS/agent-vault" ]] || fail 'Run ./build.sh first.'
/usr/bin/codesign --verify --strict "$source_app"
[[ $# -eq 0 || ( $# -eq 1 && "$1" == "--upgrade-empty-v1" ) ]] || fail 'Usage: ./install.sh [--upgrade-empty-v1]'
if [[ -L "$command_path" ]]; then
    [[ "$(readlink "$command_path")" == "$exe" ]] || fail 'A different agent-vault shortcut already exists.'
elif [[ -e "$command_path" ]]; then
    fail 'A different agent-vault command already exists.'
fi
existing="$(command -v agent-vault || true)"
[[ -z "$existing" || "$existing" == "$command_path" ]] || fail 'Another agent-vault command is already on PATH.'
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
work="$(mktemp -d "$HOME/Applications/.agent-vault.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
/usr/bin/ditto "$source_app" "$work/new.app"
/usr/bin/codesign --verify --strict "$work/new.app"
backup=''
if [[ -e "$installed" || -L "$installed" ]]; then
    [[ ${1:-} == "--upgrade-empty-v1" && ! -L "$installed" ]] || fail 'Agent Vault is already installed. No files changed.'
    plist="$installed/Contents/Info.plist"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" == com.rgbjoy.agent-vault &&
       "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" == 1.0.0 ]] || fail 'Expected Agent Vault 1.0.0.'
    /usr/bin/codesign --verify --strict "$installed"
    if /usr/sbin/lsof -t "$exe" >/dev/null 2>&1; then fail 'Quit the previous Agent Vault app first.'; fi
    names="$("$exe" list)" || fail 'Cannot verify the old Keychain. Leaving it untouched.'
    [[ -z "$names" ]] || fail 'The previous vault contains entries. Keep that build available for migration.'
    mkdir -p "$HOME/.local/share/agent-vault/backups"
    backup="$(mktemp -d "$HOME/.local/share/agent-vault/backups/v1.XXXXXXXX")/Agent Vault.app"
    mv "$installed" "$backup"
fi
if ! mv "$work/new.app" "$installed"; then
    if [[ -n "$backup" ]]; then mv "$backup" "$installed"; fi
    fail 'Could not move the new application into place.'
fi
if [[ ! -L "$command_path" ]]; then ln -s "$exe" "$command_path"; fi
"$command_path" doctor
printf 'Installed %s\n' "$installed"
if [[ -n "$backup" ]]; then printf 'Previous build saved at %s\n' "$backup"; fi
