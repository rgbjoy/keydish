import Combine
import SwiftUI
import UserNotifications

/// The menu bar continues listening after the vault window closes. Never
/// display notification payloads supplied by another process.
@MainActor
final class ActivityMonitor: NSObject, UNUserNotificationCenterDelegate {
    static let accessPreference = "notifyAutomaticAccess"
    private var changes = ActivityChanges()
    private var subscription: AnyCancellable?
    private var notification: Task<Void, Never>?

    func start(_ onUse: @escaping @MainActor ([Activity]) -> Void) {
        #if !KEYDISH_TESTS
        UNUserNotificationCenter.current().delegate = self
        #endif
        subscription = DistributedNotificationCenter.default().publisher(for: Activity.changed)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, let history = try? KeychainStore.activity() else { return }
                let uses = changes.receive(history)
                guard !uses.isEmpty else { return }
                onUse(uses)
                if uses.contains(where: \.isAutomaticRun) { notify() }
            }
        if let history = try? KeychainStore.activity() { _ = changes.receive(history) }
    }

    static func requestNotifications() async -> Bool {
        #if KEYDISH_TESTS
        return false
        #else
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true
        #endif
    }

    private func notify() {
        #if !KEYDISH_TESTS
        guard UserDefaults.standard.bool(forKey: Self.accessPreference), notification == nil else { return }
        // A launch can deliver several entries. Group bursts without postponing
        // alerts indefinitely. Keep key names, projects and tools off lock screens.
        notification = Task { [weak self] in
            defer { self?.notification = nil }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, UserDefaults.standard.bool(forKey: Self.accessPreference) else { return }
            let content = UNMutableNotificationContent()
            content.title = "Automatic key access"
            content.body = "A command used Keydish without prompting. Open Activity for details."
            content.threadIdentifier = "automatic-access"
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            try? await UNUserNotificationCenter.current().add(request)
        }
        #endif
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}

struct AccessNotificationToggle: View {
    @AppStorage(ActivityMonitor.accessPreference) private var enabled = false
    @State private var requesting = false
    @State private var denied = false

    var body: some View {
        Toggle("Notify me about automatic access", isOn: Binding(get: { enabled }, set: { value in
            guard value else { enabled = false; denied = false; return }
            requesting = true
            Task { @MainActor in
                enabled = await ActivityMonitor.requestNotifications()
                denied = !enabled
                requesting = false
            }
        }))
        .disabled(requesting)
        Text(denied ? "Allow notifications for Keydish in System Settings, then turn this on again." :
             "While Keydish is running, get a notification when a command uses a key without asking. Key names stay private.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
