#if KEYDISH_UPDATES || KEYDISH_UPDATE_TESTS
import Foundation
import Security

// Update permissions are independent of the vault. A missing purchase, an
// offline Mac or a locked Keychain must never gate a local credential operation.
struct UpdateEndpoint {
    enum Access: String { case buyers, `public` }
    let origin: String
    let access: Access

    init?(feed: String, access: String) {
        guard let url = URLComponents(string: feed), let host = url.host,
              host.wholeMatch(of: /([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}/) != nil,
              host.utf8.count <= 253, feed == "https://\(host)/appcast.xml",
              let policy = Access(rawValue: access) else { return nil }
        origin = "https://\(host)"
        self.access = policy
    }

    func allows(_ url: URL?, version: String) -> Bool {
        guard version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil else { return false }
        return url?.absoluteString == origin + "/api/download?version=" + version
    }

    // Never put a receipt in appcast URLs, release notes or Sparkle's global headers.
    func authorize(_ request: NSMutableURLRequest, version: String, code: () -> String?) {
        guard access == .buyers, request.httpMethod == "GET", allows(request.url, version: version),
              let code = code(), Self.isCode(code) else { return }
        request.setValue("Bearer " + code, forHTTPHeaderField: "Authorization")
        request.cachePolicy = .reloadIgnoringLocalCacheData
    }

    static func isCode(_ code: String) -> Bool {
        code.wholeMatch(of: /kd1_[A-Za-z0-9_-]{43}/) != nil
    }
}
#endif

#if KEYDISH_UPDATES && !KEYDISH_TESTS
import SwiftUI
import Sparkle
import LocalAuthentication

@MainActor final class KeydishUpdates: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate, ObservableObject {
    private lazy var controller = SPUStandardUpdaterController(startingUpdater: false,
        updaterDelegate: self, userDriverDelegate: self)
    private let endpoint = UpdateEndpoint(
        feed: Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? "",
        access: Bundle.main.object(forInfoDictionaryKey: "KeydishUpdateAccess") as? String ?? "")
    @Published private(set) var ready = false
    @Published private(set) var checks = false
    @Published private(set) var pending = false {
        didSet { onReminder?(pending) }
    }
    var onReminder: ((Bool) -> Void)?
    private var needsManualUpdate = false
    var requiresCode: Bool { endpoint?.access == .buyers }

    // Cloud signing re-signs a development archive. Inspect the running app
    // so a local vault never silently crosses to the Developer ID channel.
    private(set) lazy var checksOnly: Bool = {
        guard requiresCode else { return false }
        var code: SecCode?
        var requirement: SecRequirement?
        let rule = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return true }
        return SecCodeCheckValidity(code, [], requirement) != errSecSuccess
    }()

    func start() {
        guard endpoint != nil, NSClassFromString("XCTestCase") == nil else { return }
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$ready)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$checks)
        controller.startUpdater()
    }

    func check() {
        needsManualUpdate = false
        pending = false
        NSApp.activate()
        controller.updater.checkForUpdates()
    }
    func setChecks(_ value: Bool) { controller.updater.automaticallyChecksForUpdates = value }

    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                  state: SPUUserUpdateState) {
        pending = !state.userInitiated
    }
    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { pending = false }
    func standardUserDriverWillFinishUpdateSession() { pending = needsManualUpdate }

    func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool {
        !checksOnly
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        endpoint.map { $0.origin + "/appcast.xml" }
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        guard let endpoint, endpoint.allows(item.fileURL, version: item.displayVersionString) else {
            throw NSError(domain: "KeydishUpdates", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "This update does not point to the expected Keydish download."])
        }
        // Sparkle suppresses errors from scheduled checks. Leave a reminder
        // when a manual rebuild or purchase code is needed instead.
        if checksOnly || (requiresCode && downloadCode() == nil) {
            needsManualUpdate = updateCheck == .updatesInBackground
            pending = needsManualUpdate
            if !checksOnly {
                throw NSError(domain: "KeydishUpdates", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Choose Keydish → Purchase Code… and enter the code from your purchase email to download this version. Your saved entries are unaffected."])
            }
            throw NSError(domain: "KeydishUpdates", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Keydish \(item.displayVersionString) is available. Rebuild with your original Apple Development identity to keep access to this Mac’s vault. This local copy cannot install official updates."])
        }
    }

    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool {
        false // The signed feed contains inline plain-text release notes.
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        guard !checksOnly else { return }
        endpoint?.authorize(request, version: item.displayVersionString, code: downloadCode)
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.rgbjoy.keydish.update-access",
         kSecAttrAccount as String: endpoint?.origin ?? ""]
    }

    private func downloadCode() -> String? {
        guard requiresCode else { return nil }
        var request = query
        request[kSecReturnData as String] = true
        let context = LAContext()
        context.interactionNotAllowed = true
        defer { context.invalidate() }
        request[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let value = String(data: data, encoding: .utf8),
              UpdateEndpoint.isCode(value) else { return nil }
        return value
    }

    func editCode() {
        guard requiresCode, let endpoint else { return }
        NSApp.activate()
        if checksOnly {
            let alert = NSAlert()
            alert.messageText = "This copy was built locally"
            alert.informativeText = "Your purchase code is for the official download. This copy can check for updates. To keep access to this Mac’s vault, rebuild with the same Apple Development identity."
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Buyer Downloads…")
            if alert.runModal() == .alertSecondButtonReturn, let url = URL(string: endpoint.origin + "/download") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        let prompt = NSAlert()
        prompt.messageText = "Purchase Code"
        prompt.informativeText = "Enter the code from your purchase email. Keydish saves it in your login Keychain and sends it only when downloading an update from \(endpoint.origin). Your vault works without it."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        field.placeholderString = "Purchase code"
        prompt.accessoryView = field
        prompt.window.initialFirstResponder = field
        prompt.addButton(withTitle: "Save Code")
        prompt.addButton(withTitle: "Cancel")
        prompt.addButton(withTitle: "Remove Code")
        defer { field.stringValue = "" }
        let status: OSStatus
        switch prompt.runModal() {
        case .alertFirstButtonReturn:
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard UpdateEndpoint.isCode(value) else {
                report("Check the code in your purchase email and try again.")
                return
            }
            let data = [kSecValueData as String: Data(value.utf8)]
            let added = SecItemAdd(query.merging(data) { _, new in new } as CFDictionary, nil)
            status = added == errSecDuplicateItem ? SecItemUpdate(query as CFDictionary, data as CFDictionary) : added
        case .alertThirdButtonReturn:
            status = SecItemDelete(query as CFDictionary)
            if status == errSecItemNotFound { return }
        default: return
        }
        if status != errSecSuccess { report("Could not change the purchase code. Check your login Keychain.") }
    }

    private func report(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        alert.runModal()
    }
}

struct UpdateMenu: View {
    @ObservedObject var updates: KeydishUpdates
    var body: some View {
        if updates.checksOnly { Text("Local build · Update checks only") }
        Button(updates.pending ? "Show Available Update…" : "Check for Updates…", action: updates.check)
            .disabled(!updates.ready)
        Toggle("Automatically Check for Updates", isOn: Binding(get: { updates.checks }, set: { updates.setChecks($0) }))
        if updates.requiresCode { Button("Purchase Code…", action: updates.editCode) }
    }
}
#endif
