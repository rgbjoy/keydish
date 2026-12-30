import AppKit
import LocalAuthentication
import SwiftUI

@main
enum EntryPoint {
    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        #if KEYDISH_TESTS && KEYDISH_OWNER_CHECK
        if args.first == "fixture" {
            do { try Fixture.main() }
            catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
            exit(0)
        }
        #endif
        if !args.isEmpty && !args[0].hasPrefix("-psn_") { Command.main(args) }
        KeydishApp.main()
    }
}

enum VaultPanel: Identifiable {
    case activity, settings
    var id: Self { self }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var panel: VaultPanel?
    private(set) var statusItem: NSStatusItem?
    private(set) weak var vaultWindow: NSWindow?
    private(set) weak var display: Display?
    private var openWindow: OpenWindowAction?
    private let monitor = ActivityMonitor()
    private var endUse: [UUID: Task<Void, Never>] = [:]
    @Published private(set) var recentlyUsed: Set<UUID> = []
    @Published private(set) var paused: Bool?
    @Published private(set) var changingPause = false

    func refreshPause() {
        let next = try? KeychainStore.preferences().paused
        if next != paused { paused = next }
    }

    func changePause(from paused: Bool) {
        guard !changingPause else { return }
        changingPause = true
        display?.cancel()
        let action = paused ? "Resume" : "Pause"
        Task { @MainActor in
            defer { refreshPause(); changingPause = false }
            do {
                let previous = try KeychainStore.preferences()
                guard previous.paused == paused else { throw KeychainStore.conflict }
                if paused { try await previous.admin.authorize("Resume local command access to Keydish?") }
                var next = previous
                next.paused = !paused
                try KeychainStore.configure(next, from: previous)
                Activity.record(action, name: "access", project: .global)
            } catch {
                Activity.record(action, name: "access", project: .global, error: error)
                showVault()
                display?.error = error.localizedDescription
            }
        }
    }

    func highlight(_ events: [Activity]) {
        let uses = Set(events.filter(\.isUse).compactMap(\.entryID))
        guard !uses.isEmpty else { return }
        recentlyUsed.formUnion(uses)
        if UserDefaults.standard.object(forKey: KeydishBrand.menuIndicator) as? Bool != false {
            statusItem?.button?.image = KeydishBrand.menuKey(active: true)
        }
        for id in uses {
            endUse[id]?.cancel()
            endUse[id] = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self else { return }
                recentlyUsed.remove(id)
                endUse[id] = nil
                if recentlyUsed.isEmpty { statusItem?.button?.image = KeydishBrand.menuKey(active: false) }
            }
        }
    }

    #if KEYDISH_UPDATES && !KEYDISH_TESTS
    private(set) lazy var updates = KeydishUpdates()
    #endif
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        statusItem == nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        #if !KEYDISH_OWNER_CHECK || KEYDISH_WINDOW_TESTS
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = KeydishBrand.menuKey(active: false)
        item.button?.toolTip = "Keydish"
        refreshPause()
        item.menu = NSHostingMenu(rootView: statusMenu)
        statusItem = item
        monitor.start { [weak self] events in self?.highlight(events) }
        #endif
        #if KEYDISH_UPDATES && !KEYDISH_TESTS
        updates.onReminder = { [weak self] pending in
            self?.statusItem?.button?.title = pending ? " ↑" : ""
            self?.statusItem?.button?.toolTip = pending ? "Keydish update available" : "Keydish"
        }
        updates.start()
        #endif
        #if KEYDISH_WINDOW_TESTS
        WindowTests.start(self)
        #endif
    }

    @ViewBuilder private var statusMenu: some View {
        Button("Open Keydish", action: showVault)
        MenuPauseButton(app: self)
        Button("Activity…", systemImage: "clock.arrow.circlepath") { self.present(.activity) }
        Button("Settings…", systemImage: "gearshape") { self.present(.settings) }
            .keyboardShortcut(",")
        Divider()
        Button("About Keydish") { KeydishAboutPanel.show() }
        #if KEYDISH_UPDATES && !KEYDISH_TESTS
        UpdateMenu(updates: updates)
        #endif
        Divider()
        Button("Quit Keydish") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    // Track only the vault. Closing a sheet, About panel or Sparkle alert
    // must never change the Dock state or reopen the wrong window.
    func attach(_ window: NSWindow, display: Display, openWindow: OpenWindowAction) {
        self.openWindow = openWindow
        self.display = display
        guard window !== vaultWindow else { return }
        if let previous = vaultWindow {
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: previous)
        }
        vaultWindow = window
        NotificationCenter.default.addObserver(self, selector: #selector(vaultClosing),
                                               name: NSWindow.willCloseNotification, object: window)
    }

    @objc private func vaultClosing(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === vaultWindow else { return }
        // SwiftUI may reuse this same NSWindow when the scene reopens.
        // Keep the weak reference and its close observer for that case.
        display?.lock()
        guard statusItem != nil else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    func showVault() {
        NSApp.setActivationPolicy(.regular)
        if let vaultWindow, vaultWindow.isVisible || vaultWindow.isMiniaturized {
            if vaultWindow.isMiniaturized { vaultWindow.deminiaturize(nil) }
            vaultWindow.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: "keydish")
        }
        NSApp.activate()
    }

    func present(_ requested: VaultPanel) {
        showVault()
        guard panel == nil, vaultWindow?.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        display?.cancel()
        panel = requested
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard openWindow != nil else { return true }
        showVault()
        return false
    }
}

private enum KeydishAboutPanel {
    @MainActor static func show() {
        let sites = ["keydish.app", "rgbjoy.com"]
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let credits = NSMutableAttributedString(string: sites.joined(separator: "\n"),
                                               attributes: [.paragraphStyle: style])
        for site in sites {
            let range = (credits.string as NSString).range(of: site)
            credits.addAttributes([.link: URL(string: "https://\(site)")!, .foregroundColor: NSColor.linkColor],
                                  range: range)
        }
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}

private struct VaultWindow: NSViewRepresentable {
    @Environment(\.openWindow) private var openWindow
    let delegate: AppDelegate
    let display: Display

    final class Observer: NSView {
        var attach: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { attach?(window) }
        }
    }

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.attach = { [delegate, display, openWindow] window in
            delegate.attach(window, display: display, openWindow: openWindow)
        }
        return view
    }
    func updateNSView(_ view: Observer, context: Context) {}
}

struct KeydishApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Window(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Keydish",
               id: "keydish") { KeydishView(delegate: delegate) }
            .defaultSize(width: 720, height: 525)
            .windowResizability(.contentMinSize)
            .restorationBehavior(.disabled)
            .commands {
                CommandGroup(replacing: .appInfo) {
                    Button("About Keydish") { KeydishAboutPanel.show() }
                    #if KEYDISH_UPDATES && !KEYDISH_TESTS
                    UpdateMenu(updates: delegate.updates)
                    #endif
                }
                CommandGroup(replacing: .newItem) {}
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…", systemImage: "gearshape") { delegate.present(.settings) }
                        .keyboardShortcut(",")
                    Button("Activity…", systemImage: "clock.arrow.circlepath") { delegate.present(.activity) }
                }
            }
    }
}

struct EditRequest: Identifiable {
    let id = UUID()
    let entry: Entry?
}

@MainActor
final class Display: ObservableObject {
    @Published private(set) var visible: VisibleValue?
    @Published private(set) var authenticating = false
    @Published var error: String?
    @Published private(set) var copied: (revision: UUID, username: Bool)?
    @Published private(set) var copiedName: UUID?
    #if KEYDISH_WINDOW_TESTS
    let clipboard = TimedClipboard(board: WindowTests.board)
    #else
    private let clipboard = TimedClipboard(board: .general)
    #endif
    private var feedback: Task<Void, Never>?
    private var attempt: LAContext?
    private var timeout: Task<Void, Never>?

    func hide() {
        visible = nil
        timeout?.cancel()
        timeout = nil
    }

    func cancel() {
        hide()
        attempt?.invalidate()
        attempt = nil
        authenticating = false
    }

    func lock() {
        cancel()
        clipboard.clear()
        feedback?.cancel()
        copied = nil
        copiedName = nil
    }

    func copyName(_ entry: Entry) {
        cancel()
        do {
            try KeychainStore.checkCurrent(entry)
            try clipboard.write(entry.name)
            copied = nil
            copiedName = entry.revision
            feedback?.cancel()
            feedback = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.copiedName = nil
            }
        } catch { self.error = error.localizedDescription }
    }

    func copy(_ entry: Entry, username: Bool = false) {
        guard !authenticating else { return }
        do {
            if entry.signing {
                guard !username else { return }
                hide()
                try clipboard.write(KeychainStore.publicKey(entry).base64EncodedString())
            } else if let visible, visible.entry == entry {
                try visible.copy(to: clipboard, username: username)
            } else {
                guard !username else { return }
                unlock(entry, forCopy: true)
                return
            }
            didCopy(entry, username: username)
        } catch {
            hide()
            Activity.record("Copy", name: entry.name, project: entry.project, entryID: entry.activityID, error: error)
            self.error = error.localizedDescription
        }
    }

    private func didCopy(_ entry: Entry, username: Bool = false) {
        copiedName = nil
        Activity.record(entry.signing ? "Copy public key" : "Copy", name: entry.name, project: entry.project, entryID: entry.activityID)
        copied = (entry.revision, username)
        feedback?.cancel()
        feedback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.copied = nil
        }
    }

    func reveal(_ entry: Entry) { unlock(entry, forCopy: false) }

    private func unlock(_ entry: Entry, forCopy: Bool) {
        cancel()
        guard !entry.signing else { return }
        let action = forCopy ? "Copy" : "Reveal"
        let reason = forCopy
            ? "Copy \(entry.name) from \(entry.project.displayPath) to this Mac’s clipboard for 15 seconds. Other apps can read it."
            : "Reveal \(entry.name) in \(entry.project.displayPath) for 15 seconds."
        let context: LAContext
        do { context = try entry.permissions.revealGate.context() }
        catch {
            Activity.record(action, name: entry.name, project: entry.project, entryID: entry.activityID, error: error)
            self.error = error.localizedDescription
            return
        }
        attempt = context
        authenticating = true
        Task { @MainActor [self] in
            defer {
                context.invalidate()
                if attempt === context { attempt = nil; authenticating = false }
            }
            do {
                guard try await context.evaluatePolicy(entry.permissions.revealGate.policy,
                    localizedReason: reason) else { return }
                // Wait briefly for the system authentication panel to hand focus back.
                for _ in 0..<8 where !NSApp.isActive || NSApp.keyWindow == nil {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard attempt === context, NSApp.isActive, NSApp.keyWindow != nil else { return }
                let value = try VisibleValue(entry: entry, credential: KeychainStore.load(entry, context: context))
                if forCopy {
                    try value.copy(to: clipboard, username: false)
                    didCopy(entry)
                    return
                }
                visible = value
                Activity.record(action, name: entry.name, project: entry.project, entryID: entry.activityID)
                timeout = Task { @MainActor [weak self, expires = value.expires] in
                    do { try await Task.sleep(until: expires, clock: .continuous) } catch { return }
                    self?.hide()
                }
            } catch let failure as LAError {
                Activity.record(action, name: entry.name, project: entry.project, entryID: entry.activityID, error: failure)
                if attempt === context && ![.userCancel, .appCancel, .systemCancel].contains(failure.code) {
                    self.error = "Authentication failed. The value is still hidden."
                }
            } catch {
                Activity.record(action, name: entry.name, project: entry.project, entryID: entry.activityID, error: error)
                if attempt === context { self.error = error.localizedDescription }
            }
        }
    }
}

struct KeydishView: View {
    @ObservedObject var delegate: AppDelegate
    @StateObject private var display = Display()
    @State private var entries: [Entry] = []
    @State private var damaged: [DamagedEntry] = []
    @State private var showingRepairs = false
    @State private var filter = VaultFilter.all
    @State private var collapsed = Set<Project>()
    @State private var details: DetailRequest?
    @State private var history: Entry?
    @State private var events: [Activity] = []
    @State private var revokeRequest: [Entry]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var edit: EditRequest?
    @State private var deleting: Entry?
    @State private var configuring: Entry?
    @State private var preferences = Preferences()
    @State private var busy = false
    @State private var ready = false
    @State private var needsRecovery = false
    @State private var activityWarning = false
    private func refreshEvents() {
        do { events = try KeychainStore.activity() }
        catch { events = []; activityWarning = true }
    }

    private func refresh() {
        delegate.refreshPause()
        refreshEvents()
        do {
            preferences = try KeychainStore.preferences()
            let inventory = try KeychainStore.inventory()
            entries = inventory.entries
            damaged = inventory.damaged
            if damaged.isEmpty { showingRepairs = false }
            RotationReminders.sync(entries)
            ready = true
            needsRecovery = false
        } catch {
            display.cancel()
            entries = []
            damaged = []
            showingRepairs = false
            ready = false
            needsRecovery = (error as? KeydishError)?.needsRecovery == true
            if !needsRecovery { display.error = error.localizedDescription }
        }
    }

    private func repair(_ item: DamagedEntry) {
        display.cancel()
        showingRepairs = false
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let context = try await Gate.suggested.authorizedContext("Restore the original access rules for \(item.label)?")
                defer { context.invalidate() }
                try KeychainStore.repair(item, context: context)
                Activity.record("Repair", name: "entry", project: .global)
                refresh()
            } catch {
                Activity.record("Repair", name: "entry", project: .global, error: error)
                display.error = "The entry remains blocked. \(error.localizedDescription)"
            }
        }
    }

    private var repairs: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Blocked entries").font(.title2.bold())
            Text("Repair checks the protected copy and restores the original permissions, including any remaining access. You can pause command access first. Your other entries stay available.")
                .fixedSize(horizontal: false, vertical: true)
            List(damaged) { item in
                HStack {
                    Text(verbatim: item.label).font(.system(.body, design: .monospaced))
                    Spacer()
                    if item.canRepair {
                        Button("Repair…") { repair(item) }
                    } else {
                        Text("Protected copy unavailable").foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 4)
            }
            Text("If Keydish cannot verify the original, keep this Mac and arrange a replacement credential with your provider. Repair never deletes the original.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { showingRepairs = false }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 520, height: 380)
    }
    private func recover() {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await Gate.suggested.authorize("Restore Keydish permissions and keep command access paused?")
                try KeychainStore.recoverPaused()
                Activity.record("Recovery", name: "permissions", project: .global)
                refresh()
            } catch {
                Activity.record("Recovery", name: "permissions", project: .global, error: error)
                display.error = error.localizedDescription
            }
        }
    }

    private func newEntry() {
        display.cancel()
        edit = EditRequest(entry: nil)
    }

    private func revokeAll(_ snapshot: [Entry]) {
        display.cancel()
        busy = true
        let previous = preferences
        Task { @MainActor in
            defer { refresh(); busy = false }
            do { try await AutomaticAccess.revokeAll(snapshot, preferences: previous) }
            catch { display.error = error.localizedDescription }
        }
    }

    private func remove(_ target: Entry) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await target.permissions.admin.authorize("Permanently remove \(target.name) from \(target.project.displayPath)?")
                try KeychainStore.locked { try KeychainStore.remove(target) }
                Activity.record("Remove", name: target.name, project: target.project, entryID: target.activityID)
                KeychainStore.notify()
                refresh()
            } catch {
                Activity.record("Remove", name: target.name, project: target.project, entryID: target.activityID, error: error)
                display.error = error.localizedDescription
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button { delegate.changePause(from: preferences.paused) } label: {
                Label(preferences.paused ? "Resume Access" : "Pause Access",
                      systemImage: preferences.paused ? "play.circle.fill" : "pause.circle")
            }.help(preferences.paused
                ? "Authenticate to let commands request access again. Each entry’s rules still apply."
                : "Block new requests from agents, scripts and Terminal. Remembered approvals end. Running commands continue.")
            .disabled(delegate.changingPause)
            if preferences.paused {
                Text("Command access paused").foregroundStyle(.orange)
            } else {
                Label("On this Mac", systemImage: "lock.fill").foregroundStyle(.secondary)
            }
            Spacer()
            Button { delegate.present(.activity) } label: {
                if activityWarning { Label("Activity incomplete", systemImage: "exclamationmark.triangle") }
                else { Label("Activity", systemImage: "clock.arrow.circlepath") }
            }.help("Review recent requests, programs and results on this Mac")
            Button("Settings", systemImage: "gearshape") { delegate.present(.settings) }
                .help("Settings (⌘,)")
        }.font(.callout).controlSize(.regular).padding(.horizontal, 18).padding(.vertical, 13)
    }

    @ViewBuilder private var settingsEditor: some View {
        let previous = preferences
        PermissionEditor(title: "Settings", original: previous.defaults, isLogin: false,
                         settings: previous) { updated, settings in
            do {
                try await previous.admin.authorize("Save Keydish settings and end remembered approvals?")
                var requested = settings
                requested.defaults = updated
                try KeychainStore.configure(requested, from: previous)
                Activity.record("Change", name: "settings", project: .global)
                refresh()
            } catch {
                Activity.record("Change", name: "settings", project: .global, error: error)
                throw error
            }
        }
    }

    private func updatePermissions(_ entry: Entry, _ next: Permissions) async throws {
        var revoked = entry.permissions
        revoked.trusted = nil
        let forgetting = entry.permissions.trusted != nil && next == revoked
        let action = forgetting ? "Forget Command" : "Permissions"
        let operation = forgetting ? "Forget the command" : "Change permissions"
        defer { refresh() }
        do {
            let context = try await entry.permissions.admin.authorizedContext(
                "\(operation) for \(entry.name) in \(entry.project.displayPath)?")
            defer { context.invalidate() }
            try KeychainStore.changePermissions(entry, to: next, context: context)
            Activity.record(action, name: entry.name, project: entry.project, entryID: entry.activityID)
        } catch {
            Activity.record(action, name: entry.name, project: entry.project, entryID: entry.activityID, error: error)
            throw error
        }
    }

    private func forget(_ entry: Entry) {
        guard !busy, entry.permissions.trusted != nil else { return }
        display.cancel()
        busy = true
        Task { @MainActor in
            defer { busy = false }
            var next = entry.permissions
            next.trusted = nil
            do { try await updatePermissions(entry, next) }
            catch { display.error = "Could not confirm revocation. Check access before continuing. \(error.localizedDescription)" }
        }
    }

    private func rulesEditor(_ entry: Entry) -> some View {
        PermissionEditor(title: "\(entry.project.displayPath) / \(entry.name)", original: entry.permissions, isLogin: entry.isLogin,
                         signing: entry.signing, revision: preferences.revision) { next, _ in
            try await updatePermissions(entry, next)
        }
    }

    @ViewBuilder private var emptyView: some View {
        VStack(spacing: 13) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().frame(width: 94, height: 94)
            Text("No secrets yet").font(.title2.bold())
            Text("Generate keys and save logins offline in your Mac’s Keychain.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            Button(action: newEntry) { Label("Add Secret", systemImage: "plus") }
                .keyboardShortcut("n").controlSize(.large).buttonStyle(.borderedProminent)
                .padding(.top, 7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var searchBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search names and projects", text: $search).textFieldStyle(.plain)
                    .onChange(of: search) { display.cancel() }
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            Picker("Show", selection: $filter) {
                ForEach(VaultFilter.allCases) { choice in
                    Label(choice.rawValue, systemImage: choice.icon).tag(choice)
                }
            }.labelsHidden().frame(width: 168)
             .onChange(of: filter) { display.cancel(); collapsed.removeAll() }
            Button(action: newEntry) { Label("Add Secret", systemImage: "plus") }
                .keyboardShortcut("n").controlSize(.large).buttonStyle(.borderedProminent)
        }.padding(18)
    }

    @ViewBuilder private func projectSection(_ project: Project, entries: [Entry], at now: Date) -> some View {
        let expanded = !collapsed.contains(project) || !search.isEmpty
        VStack(alignment: .leading, spacing: 6) {
            Button {
                display.cancel()
                if !collapsed.insert(project).inserted { collapsed.remove(project) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption.bold()).frame(width: 10)
                    Image(systemName: project == .global ? "globe" : "folder")
                    Text(verbatim: project.label).fontWeight(.semibold).lineLimit(1)
                    Text(String(entries.count)).foregroundStyle(.secondary)
                    Spacer()
                    if project != .global {
                        Text(verbatim: project.displayPath).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                    }
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(project.description)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .disabled(!search.isEmpty)
            if expanded {
                VStack(spacing: 0) {
                    ForEach(entries) { entry in
                        if entry.id != entries.first?.id { Divider().padding(.leading, 14) }
                        row(entry, at: now)
                    }
                }.background(.background, in: RoundedRectangle(cornerRadius: 14))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    @ViewBuilder private func results(at now: Date) -> some View {
        let filtered = entries.filter { entry in
            filter.includes(entry, preferences: preferences, at: now) &&
            (search.isEmpty || entry.name.localizedCaseInsensitiveContains(search) ||
             entry.project.displayPath.localizedCaseInsensitiveContains(search))
        }
        let groups = Dictionary(grouping: filtered, by: \.project)
        let projects = groups.keys.sorted { first, second in
            if first == .global || second == .global { return second != .global }
            return (first.description, first.id) < (second.description, second.id)
        }
        if filter == .automatic {
            HStack(spacing: 14) {
                if preferences.paused {
                    Text("Access is paused. Existing timers continue until they expire.")
                } else {
                    Text("These keys can be used without another prompt, within their limits.")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Revoke All…") {
                        display.cancel()
                        revokeRequest = entries.filter { $0.hasAutomaticAccess(preferences: preferences) }
                    }
                    .disabled(!entries.contains { $0.hasAutomaticAccess(preferences: preferences, at: now) })
                }
            }.font(.callout).padding(.horizontal, 18).padding(.bottom, 12)
        } else if filter == .remembered {
            Text("Includes ended approvals. Pause Access ends all remembered approvals.")
                .font(.callout).foregroundStyle(.secondary).padding(.bottom, 12)
        }
        if filtered.isEmpty {
            if !search.isEmpty { ContentUnavailableView.search(text: search) }
            else { ContentUnavailableView(filter.emptyMessage, systemImage: filter.icon) }
        } else {
            ScrollView {
                LazyVStack(spacing: 18) {
                    ForEach(projects, id: \.self) { project in
                        projectSection(project, entries: groups[project] ?? [], at: now)
                    }
                }.padding(.horizontal, 18).padding(.bottom, 16)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if needsRecovery {
                ContentUnavailableView {
                    Label("Permissions need recovery", systemImage: "lock.trianglebadge.exclamationmark")
                } description: {
                    Text("Your entries stay in place. Recovery pauses command access and blocks commands from creating entries. Review Settings before you resume access.")
                } actions: {
                    Button("Recover Permissions…", action: recover)
                }
            } else if !ready {
                ContentUnavailableView("Keydish unavailable", systemImage: "lock.slash")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if !damaged.isEmpty {
                    HStack {
                        Label("Some entries are blocked by unreadable permissions.", systemImage: "exclamationmark.triangle")
                        Spacer()
                        Button("Review…") { display.cancel(); showingRepairs = true }
                    }.padding(.horizontal, 18).padding(.top, 12)
                }
                if entries.isEmpty && damaged.isEmpty {
                    emptyView
                } else if entries.isEmpty {
                    ContentUnavailableView("No readable entries", systemImage: "lock.trianglebadge.exclamationmark")
                } else {
                    searchBar
                    TimelineView(.periodic(from: .now, by: 5)) { time in
                        results(at: time.date)
                    }
                }
            }
            Divider()
            footer.disabled(!ready)
        }
        .frame(minWidth: 650, minHeight: 365)
        .background(VaultWindow(delegate: delegate, display: display))
        .disabled(busy)
        .onAppear { refresh() }
        .onDisappear { display.lock() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in display.lock() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in display.hide() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in display.hide() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in display.lock() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in display.lock() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in display.lock() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: KeychainStore.changed)) { _ in
            display.cancel()
            refresh()
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Activity.changed)) { _ in refreshEvents() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Activity.failed)) { _ in
            activityWarning = true
        }
        .sheet(item: $edit) { request in
            Editor(entry: request.entry, preferences: preferences) {
                edit = nil; search = ""; filter = .all; collapsed.removeAll(); refresh()
            }
        }
        .sheet(item: $details) { request in
            EntryDetails(entry: request.entry, mode: request.mode) { saved in
                details = nil
                if saved.id != request.entry.id {
                    filter = .all
                    collapsed.remove(saved.project)
                    search = ""
                }
                refresh()
                if saved.rotationDate != nil, saved.rotationDate != request.entry.rotationDate {
                    RotationReminders.sync(entries, requestPermission: true)
                }
            }
        }
        .sheet(item: $history) { entry in ActivityView(entry: entry) }
        .sheet(item: $configuring) { entry in rulesEditor(entry) }
        .sheet(item: $delegate.panel) { panel in
            switch panel {
            case .settings:
                if ready && !busy {
                    settingsEditor.environmentObject(delegate)
                } else {
                    VStack(spacing: 16) {
                        Text("Settings are unavailable while the vault is busy or needs recovery.")
                        Button("OK") { delegate.panel = nil }.keyboardShortcut(.defaultAction)
                    }.padding(24)
                }
            case .activity: ActivityView()
            }
        }
        .sheet(isPresented: $showingRepairs) { repairs }
        .alert("Cannot complete request", isPresented: Binding(get: { display.error != nil }, set: { if !$0 { display.error = nil } })) {
            Button("OK") { display.error = nil }
        } message: { Text(display.error ?? "") }
        .alert("Revoke automatic access across all projects?", isPresented: Binding(
            get: { revokeRequest != nil }, set: { if !$0 { revokeRequest = nil } }
        ), presenting: revokeRequest) { snapshot in
            Button("Revoke All", role: .destructive) { revokeAll(snapshot) }
            Button("Cancel", role: .cancel) {}
        } message: { snapshot in
            Text("This affects \(snapshot.count) keys, including those hidden by search. Active remembered commands will be forgotten. Other automatic keys will switch to App only. Running programs keep the values they already received.")
        }
        .alert("Remove this entry?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { target in
            Button("Remove", role: .destructive) {
                remove(target)
            }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("Removing \(target.name) from \(target.project.displayPath) permanently deletes it from this Mac. It stays active at the provider.")
        }
    }

    private func copyButton(_ entry: Entry, value: String? = nil, username: Bool = false) -> some View {
        let gate = entry.permissions.revealGate
        let copied = display.copied?.revision == entry.revision && display.copied?.username == username
        let field = entry.signing ? "public key" : username ? "username" : entry.isLogin ? "password" : "secret"
        let label = "Copy \(field) for \(entry.name)"
        let rule = entry.signing ? "Public key only" : gate.label
        return Button { display.copy(entry, username: username) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: value ?? entry.name)
                    .font(.system(.body, design: .monospaced).weight(value == nil ? .medium : .regular))
                    .lineLimit(value == nil ? 1 : nil).truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(copied ? Color.green : Color.secondary)
                    .frame(width: 16)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(display.authenticating)
        .accessibilityLabel(label)
        .accessibilityValue(copied ? "Copied" : "")
        .help(copied ? "Copied for 15 seconds" : "\(label) · \(rule) · 15 seconds")
    }

    @ViewBuilder private func row(_ entry: Entry, at now: Date) -> some View {
        let highlighted = delegate.recentlyUsed.contains(entry.activityID)
        let shown = display.visible?.entry == entry
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: entry.icon).font(.system(size: 17, weight: .medium))
                    .foregroundStyle(highlighted ? Color.white : Color.secondary).frame(width: 34, height: 34)
                    .background(highlighted ? KeydishBrand.accent : Color.secondary.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    if entry.signing || entry.permissions.revealGate != .deny {
                        copyButton(entry)
                    } else {
                        Text(verbatim: entry.name)
                            .font(.system(.body, design: .monospaced).weight(.medium))
                            .lineLimit(1).truncationMode(.middle).help("Copy disabled for \(entry.name)")
                    }
                    let limits = entry.permissions.summary(login: entry.isLogin)
                    let subtitle = [entry.signing ? "Signing key · Copies public key" : entry.kind, limits].filter { !$0.isEmpty }.joined(separator: "  ·  ")
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(entry.project.description + "  " + limits)
                    if filter == .automatic, entry.permissions.trusted == nil {
                        let program = entry.permissions.program?.path ?? "Any program"
                        Text(verbatim: program).lineLimit(1).truncationMode(.middle)
                            .font(.caption).help(program)
                    }
                    rowInfo(entry, at: now)
                }
                Spacer()
                Button { display.cancel(); configuring = entry } label: {
                    Label(entry.permissions.state(at: now, revision: preferences.revision, signing: entry.signing),
                          systemImage: entry.permissions.use.symbol)
                }.help("Edit command access and permissions")
                Button {
                    if shown { display.hide() } else { display.reveal(entry) }
                } label: {
                    let gate = entry.permissions.revealGate
                    Label(shown ? "Hide" : (gate == .deny ? "Hidden" : "Reveal"),
                          systemImage: shown || gate == .deny ? "eye.slash" : (gate == .touch ? "touchid" : "lock"))
                }.disabled(display.authenticating || entry.permissions.reveal == .deny)
                    .help("Reveal · \(entry.permissions.revealGate.label)")
                Menu {
                    Button("Copy Key Name", systemImage: "doc.on.doc") { display.copyName(entry) }
                    Button("View Activity…", systemImage: "clock.arrow.circlepath") { display.cancel(); history = entry }
                    Divider()
                    Button("Rename…") { editDetails(entry, .rename) }
                    Button("Move to Project…") { editDetails(entry, .move) }
                    Button("Notes & Reminder…") { editDetails(entry, .details) }
                    Button("Permissions…") { display.cancel(); configuring = entry }
                    if !entry.signing { Button("Replace…") { display.cancel(); edit = EditRequest(entry: entry) } }
                    Button("Remove…", role: .destructive) { display.cancel(); deleting = entry }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Actions for \(entry.name)")
            }
            if let grant = entry.permissions.trusted {
                HStack {
                    Text(verbatim: grant.path).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Forget Command…") { forget(entry) }
                        .help("Authenticate to revoke this command now")
                }.padding(.leading, 46)
            }
            if shown, let item = display.visible {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if let username = item.credential.username {
                            copyButton(entry, value: username, username: true)
                            Divider()
                        }
                        copyButton(entry, value: item.credential.value)
                    }.font(.system(.body, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 130).fixedSize(horizontal: false, vertical: true)
                .privacySensitive().accessibilityHidden(true)
                .padding(12).background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }
        }.padding(14)
        .background(highlighted ? KeydishBrand.accent.opacity(0.13) : .clear)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: highlighted)
    }

    private func editDetails(_ entry: Entry, _ mode: EntryDetails.Mode) {
        display.cancel()
        details = DetailRequest(entry: entry, mode: mode)
    }

    @ViewBuilder private func rowInfo(_ entry: Entry, at now: Date) -> some View {
        let last = Activity.lastUse(of: entry, in: events)
        HStack(spacing: 6) {
            if entry.rotationDue(at: now) {
                Button { editDetails(entry, .details) } label: {
                    Label("Rotation due", systemImage: "calendar.badge.exclamationmark")
                }.foregroundStyle(.orange)
            }
            if entry.note != nil {
                Button { editDetails(entry, .details) } label: { Image(systemName: "note.text") }
                    .accessibilityLabel("View notes")
            }
            if display.copiedName == entry.revision {
                Label("Key name copied", systemImage: "checkmark").foregroundStyle(.green)
            } else if let last {
                Button { display.cancel(); history = entry } label: {
                    Text("Last used \(last.date, style: .relative) ago by \(last.program)")
                        .lineLimit(1).truncationMode(.middle)
                }.help("View Activity for \(entry.name)")
            }
        }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
    }
}
