import AppKit
import SwiftUI
import UserNotifications

enum KeydishBrand {
    static let blue = NSColor(srgbRed: 7 / 255, green: 93 / 255, blue: 171 / 255, alpha: 1)
    static let accent = Color(nsColor: blue)
    static let menuIndicator = "highlightMenuKey"

    @MainActor static func menuKey(active: Bool) -> NSImage? {
        guard let key = NSImage(systemSymbolName: "key.horizontal.fill", accessibilityDescription: "Keydish") else { return nil }
        guard active else { return key }
        let image = key.withSymbolConfiguration(.init(paletteColors: [blue])) ?? key
        image.isTemplate = false
        image.accessibilityDescription = "Keydish key used"
        return image
    }
}

// The menu remains available when the vault window has closed. Never invert
// a new policy on the basis of a label displayed before a settings change.
struct MenuPauseButton: View {
    @ObservedObject var app: AppDelegate
    var body: some View {
        let paused = app.paused
        Button(paused == true ? "Resume Access" : "Pause Access",
               systemImage: paused == true ? "play.circle.fill" : "pause.circle") {
            if let paused { app.changePause(from: paused) }
        }.disabled(paused == nil || app.changingPause)
    }
}

enum VaultFilter: String, CaseIterable, Identifiable {
    case all = "All keys"
    case automatic = "Automatic access"
    case remembered = "Remembered"
    case due = "Rotation due"
    var id: Self { self }
    var icon: String {
        switch self {
        case .all: "key.horizontal"
        case .automatic: "bolt"
        case .remembered: "checkmark.shield"
        case .due: "calendar"
        }
    }

    func includes(_ entry: Entry, preferences: Preferences, at date: Date) -> Bool {
        switch self {
        case .all: true
        case .automatic: entry.hasAutomaticAccess(preferences: preferences, at: date)
        case .remembered: entry.permissions.trusted != nil
        case .due: entry.rotationDue(at: date)
        }
    }

    var emptyMessage: String {
        switch self {
        case .all: "No keys"
        case .automatic: "No keys available without approval"
        case .remembered: "No remembered commands"
        case .due: "No rotations due"
        }
    }
}

struct DetailRequest: Identifiable {
    let id = UUID()
    let entry: Entry
    let mode: EntryDetails.Mode
}

// Dates remain visible in the vault even when Mac notifications are disabled.
// Notification identifiers contain random IDs only, never a name or project path.
@MainActor
enum RotationReminders {
    private static let prefix = "keydish.rotation."
    private static var pending: Task<Void, Never>?

    static func triggerDate(for day: Date, calendar: Calendar = .current) -> Date? {
        calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)
    }

    static func sync(_ entries: [Entry], requestPermission: Bool = false) {
        #if !KEYDISH_TESTS
        let reminders = entries.compactMap { entry -> (String, Date)? in
            guard let date = entry.rotationDate, let fire = triggerDate(for: date), fire > Date() else { return nil }
            return (prefix + entry.activityID.uuidString, fire)
        }
        pending?.cancel()
        pending = Task {
            let center = UNUserNotificationCenter.current()
            if requestPermission { _ = await ActivityMonitor.requestNotifications() }
            let status = await center.notificationSettings().authorizationStatus
            guard !Task.isCancelled, status == .authorized || status == .provisional else { return }
            let queued = await center.pendingNotificationRequests()
            guard !Task.isCancelled else { return }
            let desired = Set(reminders.map(\.0))
            let obsolete = queued.map(\.identifier).filter { $0.hasPrefix(prefix) && !desired.contains($0) }
            if !obsolete.isEmpty { center.removePendingNotificationRequests(withIdentifiers: obsolete) }
            for (id, fire) in reminders {
                guard !Task.isCancelled else { return }
                if let old = queued.first(where: { $0.identifier == id })?.trigger as? UNCalendarNotificationTrigger,
                   old.nextTriggerDate() == fire { continue }
                let content = UNMutableNotificationContent()
                content.title = "Key rotation due"
                content.body = "Open Keydish and select Rotation due to review your keys."
                let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
                let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
                try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
        #endif
    }
}
