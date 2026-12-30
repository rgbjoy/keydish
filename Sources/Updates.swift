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

@MainActor final class KeydishUpdates: NSObject, SPUUpdaterDelegate, ObservableObject {
    private lazy var controller = SPUStandardUpdaterController(startingUpdater: false,
        updaterDelegate: self, userDriverDelegate: nil)
    private let endpoint = UpdateEndpoint(
        feed: Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? "",
        access: Bundle.main.object(forInfoDictionaryKey: "KeydishUpdateAccess") as? String ?? "")
    @Published private(set) var ready = false
    @Published private(set) var checks = false
    var requiresCode: Bool { endpoint?.access == .buyers }

    func start() {
        guard endpoint != nil, NSClassFromString("XCTestCase") == nil else { return }
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$ready)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$checks)
        controller.startUpdater()
    }

    func check() { controller.updater.checkForUpdates() }
    func setChecks(_ value: Bool) { controller.updater.automaticallyChecksForUpdates = value }

    func feedURLString(for updater: SPUUpdater) -> String? {
        endpoint.map { $0.origin + "/appcast.xml" }
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        guard let endpoint, endpoint.allows(item.fileURL, version: item.displayVersionString) else {
            throw NSError(domain: "KeydishUpdates", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "This update does not point to the expected Keydish download."])
        }
        if requiresCode && downloadCode() == nil {
            throw NSError(domain: "KeydishUpdates", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Enter your update code in the Keydish menu to download this version. Your saved entries are unaffected."])
        }
    }

    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool {
        false // The signed feed contains inline plain-text release notes.
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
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
        let prompt = NSAlert()
        prompt.messageText = "Official updates"
        prompt.informativeText = "Enter the download code from your receipt. Keydish saves it in your login Keychain and sends it only when downloading an update from \(endpoint.origin). Your vault works without it."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        field.placeholderString = "Update code"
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
                report("Check the update code on your receipt and try again.")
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
        if status != errSecSuccess { report("Could not change the update code. Check your login Keychain.") }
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
        Button("Check for Updates…", action: updates.check).disabled(!updates.ready)
        Toggle("Automatically Check for Updates", isOn: Binding(get: { updates.checks }, set: { updates.setChecks($0) }))
        if updates.requiresCode { Button("Update Code…", action: updates.editCode) }
    }
}
#endif
