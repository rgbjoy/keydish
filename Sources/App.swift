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
        item.button?.image = NSImage(systemSymbolName: "key.horizontal.fill", accessibilityDescription: "Keydish")
        item.button?.toolTip = "Keydish"
        item.menu = NSHostingMenu(rootView: statusMenu)
        statusItem = item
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
            Activity.record("Copy", name: entry.name, project: entry.project, error: error)
            self.error = error.localizedDescription
        }
    }

    private func didCopy(_ entry: Entry, username: Bool = false) {
        Activity.record(entry.signing ? "Copy public key" : "Copy", name: entry.name, project: entry.project)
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
            Activity.record(action, name: entry.name, project: entry.project, error: error)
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
                Activity.record(action, name: entry.name, project: entry.project)
                timeout = Task { @MainActor [weak self, expires = value.expires] in
                    do { try await Task.sleep(until: expires, clock: .continuous) } catch { return }
                    self?.hide()
                }
            } catch let failure as LAError {
                Activity.record(action, name: entry.name, project: entry.project, error: failure)
                if attempt === context && ![.userCancel, .appCancel, .systemCancel].contains(failure.code) {
                    self.error = "Authentication failed. The value is still hidden."
                }
            } catch {
                Activity.record(action, name: entry.name, project: entry.project, error: error)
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
    @State private var rememberedOnly = false
    @State private var search = ""
    @State private var edit: EditRequest?
    @State private var deleting: Entry?
    @State private var configuring: Entry?
    @State private var preferences = Preferences()
    @State private var busy = false
    @State private var ready = false
    @State private var needsRecovery = false
    @State private var activityWarning = false
    private var filtered: [Entry] {
        entries.filter {
            (!rememberedOnly || $0.permissions.trusted != nil) &&
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.project.displayPath.localizedCaseInsensitiveContains(search))
        }
    }
    private func refresh() {
        do {
            preferences = try KeychainStore.preferences()
            let inventory = try KeychainStore.inventory()
            entries = inventory.entries
            damaged = inventory.damaged
            if damaged.isEmpty { showingRepairs = false }
            if !entries.contains(where: { $0.permissions.trusted != nil }) { rememberedOnly = false }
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

    private func changePause() {
        display.cancel()
        busy = true
        let previous = preferences
        let action = previous.paused ? "Resume" : "Pause"
        Task { @MainActor in
            defer { busy = false }
            do {
                if previous.paused { try await previous.admin.authorize("Resume local command access to Keydish?") }
                var next = previous
                next.paused.toggle()
                try KeychainStore.configure(next, from: previous)
                Activity.record(action, name: "access", project: .global)
                refresh()
            } catch {
                Activity.record(action, name: "access", project: .global, error: error)
                display.error = error.localizedDescription
            }
        }
    }

    private func remove(_ target: Entry) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await target.permissions.admin.authorize("Permanently remove \(target.name) from \(target.project.displayPath)?")
                try KeychainStore.locked { try KeychainStore.remove(target) }
                Activity.record("Remove", name: target.name, project: target.project)
                KeychainStore.notify()
                refresh()
            } catch {
                Activity.record("Remove", name: target.name, project: target.project, error: error)
                display.error = error.localizedDescription
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button(action: changePause) {
                Label(preferences.paused ? "Resume Access" : "Pause Access",
                      systemImage: preferences.paused ? "play.circle.fill" : "pause.circle")
            }.help(preferences.paused
                ? "Authenticate to let commands request access again. Each entry’s rules still apply."
                : "Block new requests from agents, scripts and Terminal. Remembered approvals end. Running commands continue.")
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
            Activity.record(action, name: entry.name, project: entry.project)
        } catch {
            Activity.record(action, name: entry.name, project: entry.project, error: error)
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
                    .onChange(of: search) { display.hide() }
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            if entries.contains(where: { $0.permissions.trusted != nil }) {
                Toggle("Remembered", isOn: $rememberedOnly)
                    .toggleStyle(.button)
                    .help("Show saved commands, including ended approvals")
                    .onChange(of: rememberedOnly) { display.cancel() }
            }
            Button(action: newEntry) { Label("Add Secret", systemImage: "plus") }
                .keyboardShortcut("n").controlSize(.large).buttonStyle(.borderedProminent)
        }.padding(18)
    }

    @ViewBuilder private var results: some View {
        if filtered.isEmpty {
            ContentUnavailableView.search(text: search)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(filtered) { entry in
                        if entry.id != filtered.first?.id { Divider().padding(.leading, 14) }
                        row(entry)
                    }
                }.background(.background, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 18).padding(.bottom, 16)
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
                    if rememberedOnly {
                        Text("Pause Access ends all remembered approvals. Use Forget Command to revoke one.")
                            .font(.callout).foregroundStyle(.secondary).padding(.bottom, 12)
                    }
                    results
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
        .onReceive(DistributedNotificationCenter.default().publisher(for: Activity.failed)) { _ in
            activityWarning = true
        }
        .sheet(item: $edit) { request in
            Editor(entry: request.entry, preferences: preferences) { edit = nil; search = ""; refresh() }
        }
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

    @ViewBuilder private func row(_ entry: Entry) -> some View {
        let shown = display.visible?.entry == entry
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: entry.icon).font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.tint).frame(width: 34, height: 34)
                    .background(.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    if entry.signing || entry.permissions.revealGate != .deny {
                        copyButton(entry)
                    } else {
                        Text(verbatim: entry.name)
                            .font(.system(.body, design: .monospaced).weight(.medium))
                            .lineLimit(1).truncationMode(.middle).help("Copy disabled for \(entry.name)")
                    }
                    let limits = entry.permissions.summary(login: entry.isLogin)
                    let subtitle = [entry.project.displayPath, entry.signing ? "Signing key · Copies public key" : entry.kind, limits].filter { !$0.isEmpty }.joined(separator: "  ·  ")
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(entry.project.description + "  " + limits)
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: 15)) { time in
                    Button { display.cancel(); configuring = entry } label: {
                        Label(entry.permissions.state(at: time.date, revision: preferences.revision, signing: entry.signing),
                              systemImage: entry.permissions.use.symbol)
                    }.help("Edit command access and permissions")
                }
                Button {
                    if shown { display.hide() } else { display.reveal(entry) }
                } label: {
                    let gate = entry.permissions.revealGate
                    Label(shown ? "Hide" : (gate == .deny ? "Hidden" : "Reveal"),
                          systemImage: shown || gate == .deny ? "eye.slash" : (gate == .touch ? "touchid" : "lock"))
                }.disabled(display.authenticating || entry.permissions.reveal == .deny)
                    .help("Reveal · \(entry.permissions.revealGate.label)")
                Menu {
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
    }
}
