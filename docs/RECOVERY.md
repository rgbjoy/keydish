# Recover access to Keydish

Keydish can repair some damaged records on the original Mac. Each private device key is tied to that Mac. Copying the app, the Keychain file or an installer backup to another computer cannot recreate these keys.

## Before using a valuable credential

- Keep a separate, verified way to access the provider. Practice revoking a disposable token and issuing a replacement. Keep recovery codes outside Keydish.
- For a locally generated secret, plan how the consuming system will accept a replacement. If it protects existing encrypted data, verify that you can still decrypt that data before retiring a key. Keep the only copy of an irreplaceable secret out of Keydish.
- For signing, arrange an independent way to register a new public key with each verifier. Keep old public keys for checking historical signatures. Keydish cannot move a private signing key.
- Before changing Touch ID enrollment, review each affected entry on the original Mac. If the value is still accessible, authenticate to change the relevant approval, reveal and administration rules to Mac authentication or arrange replacement first. Changing the enrolled set can permanently prevent access. See [Apple’s enrollment guidance](https://developer.apple.com/documentation/security/secaccesscontrolcreateflags/biometrycurrentset).

## If one entry is blocked

1. Choose **Pause Access** if you want to prevent use while you check the record. Pausing ends remembered approvals and leaves existing timers running.
2. Choose **Review**. Check the name and project identifier. If available, choose **Repair** and authenticate. It verifies the sealed copy before restoring the original permission metadata. Other entries remain usable unless command access is paused.
3. Check the restored permissions before resuming. Existing one-run, timed and unattended rules still apply. If verification fails, keep the original intact. Check that the correct Mac, login Keychain and signing identity are in use, then arrange a provider replacement if needed. Keydish cannot reconstruct a damaged value.

## If global permissions are missing

Choose **Recover Permissions** and authenticate. Recovery preserves entries and pauses command access. Inspect individual entries and **Settings** before choosing **Resume Access**. Decide separately whether commands should generate new secrets or import existing ones. Both are disabled during recovery. Repairing global settings cannot restore a device key.

## Moving to another Mac or changing signing channels

1. Keep the old Mac and original signed client available. Do not remove the old app or revoke your only access while testing. Use the old app to identify what needs moving, including entries hidden from the CLI.
2. On the new Mac install a verified client. Recreate each project scope using **Choose Project** or check the intended folder with `keydish doctor`. Begin with **Ask every time**.
3. Issue fresh provider tokens. For generated secrets, coordinate the change with the consuming application. For signing keys, register the new public key and verify a test signature before making the change permanent. Use only trusted tools and non-sensitive test inputs.
4. Verify the new credential works for the intended operation. Revoke the old credential at the provider when ready. Preserve access to older data and verification keys as required. Deleting an entry locally has no effect on the provider.

On a lost Mac, revoke affected credentials at their providers using your independent recovery method. Follow the same replacement process. Do not assume that access timers recall credentials already delivered.

## Migrating a prototype vault

Upgrading from the 4.0 preview ends indefinite command approvals. Review older automatic signing policies in Permissions and save them as **Ask every time** before signing.

For an empty Keydish 2 or 3 installation, use the matching installer option `--upgrade-empty-v2` or `--upgrade-empty-v3`. Use `--upgrade-empty-v1` only for an empty Agent Vault prototype. These options do not transfer credentials.

### Upgrading a populated v2 or v3 installation

Keep the original client and CLI in place. Build the new version from trusted source in a separate directory. Keydish 1.x retains the 4.x preview’s Keychain service, separate from the older v2 and v3 services. Use the new app from its build directory and its own `Contents/MacOS/keydish` executable by absolute path while you follow the replacement steps above. Avoid running both apps simultaneously. Check the version and location before each operation. Do not run the empty-store installers against a populated vault.

Once the replacements are independently verified, quit both apps. Archive the previous signed app intact and preserve your recovery materials. The existing CLI shortcut can be reused only if it already points at the documented personal installation path. The normal installer refuses conflicting shortcuts or an existing destination. Keep the old entries until you have confirmed the transition. Never erase Keychain items to satisfy an installer check.
