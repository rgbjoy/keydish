# Public verification key only. Sparkle's matching private key stays in the
# publisher's login Keychain under its own "keydish" account.
keydish_update_config() {
    local plist="$1" origin="${KEYDISH_UPDATE_ORIGIN:-}" access="${KEYDISH_UPDATE_ACCESS:-}"
    local pattern='^https://([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$'
    if [[ ! "$origin" =~ $pattern || ${#origin} -gt 261 ]]; then
        echo 'Set KEYDISH_UPDATE_ORIGIN to the publisher’s HTTPS origin, without a trailing slash.' >&2
        return 1
    fi
    if [[ "$access" != buyers && "$access" != public ]]; then
        echo 'Set KEYDISH_UPDATE_ACCESS to buyers or public.' >&2
        return 1
    fi
    plutil -insert SUFeedURL -string "$origin/appcast.xml" "$plist"
    plutil -insert SUPublicEDKey -string 'blFd8/BBMY0eo2OeJE3xbjFkKzI4wVgfrOiEsUwjnms=' "$plist"
    plutil -insert KeydishUpdateAccess -string "$access" "$plist"
    plutil -insert SUVerifyUpdateBeforeExtraction -bool YES "$plist"
    plutil -insert SURequireSignedFeed -bool YES "$plist"
    plutil -insert SURequireFeedBundleIdentifier -bool YES "$plist"
    plutil -insert SUSendProfileInfo -bool NO "$plist"
    # Sparkle asks for permission to check automatically on the second run.
    # Until the user opts in, only a manual check may contact the publisher.
    plutil -insert SUAutomaticallyUpdate -bool NO "$plist"
}
