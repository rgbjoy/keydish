import AppKit
import LocalAuthentication
import SwiftUI

@main
enum EntryPoint {
    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if !args.isEmpty && !args[0].hasPrefix("-psn_") { Command.main(args) }
        KeydishApp.main()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
}

struct KeydishApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Window("Keydish", id: "keydish") { KeydishView() }
            .defaultSize(width: 720, height: 525)
            .windowResizability(.contentMinSize)
            .restorationBehavior(.disabled)
            .commands { CommandGroup(replacing: .newItem) {} }
    }
}

struct EditRequest: Identifiable {
    let id = UUID()
    let entry: Entry?
}

struct VisibleValue: Identifiable {
    let id = UUID()
    let name: String
    let credential: Credential
}

@MainActor
final class Display: ObservableObject {
    @Published private(set) var visible: VisibleValue?
    @Published private(set) var authenticating = false
    @Published var error: String?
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

    func reveal(_ entry: Entry) {
        cancel()
        let context: LAContext
        do { context = try entry.permissions.reveal.context() }
        catch { self.error = error.localizedDescription; return }
        attempt = context
        authenticating = true
        Task { @MainActor [self] in
            defer {
                context.invalidate()
                if attempt === context { attempt = nil; authenticating = false }
            }
            do {
                guard try await context.evaluatePolicy(entry.permissions.reveal.policy,
                    localizedReason: "Reveal \(entry.name) in Keydish for 15 seconds.") else { return }
                // Wait briefly for the system authentication panel to hand focus back.
                for _ in 0..<8 where !NSApp.isActive || NSApp.keyWindow == nil {
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard attempt === context, NSApp.isActive, NSApp.keyWindow != nil else { return }
                visible = VisibleValue(name: entry.name, credential: try KeychainStore.load(entry))
                timeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    self?.hide()
                }
            } catch let failure as LAError {
                if attempt === context && ![.userCancel, .appCancel, .systemCancel].contains(failure.code) {
                    self.error = "Touch ID did not verify the request. The value is still hidden."
                }
            } catch {
                if attempt === context { self.error = error.localizedDescription }
            }
        }
    }
}

struct KeydishView: View {
    @StateObject private var display = Display()
    @State private var entries: [Entry] = []
    @State private var search = ""
    @State private var edit: EditRequest?
    @State private var deleting: Entry?
    @State private var configuring: Entry?
    @State private var preferences = Preferences()
    @State private var showingDefaults = false
    @State private var busy = false
    @State private var ready = false
    private var filtered: [Entry] {
        search.isEmpty ? entries : entries.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }
    private func refresh() {
        do {
            entries = try KeychainStore.entries()
            preferences = try KeychainStore.preferences()
            ready = true
        } catch {
            display.cancel()
            entries = []
            ready = false
            display.error = error.localizedDescription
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
        Task { @MainActor in
            defer { busy = false }
            do {
                if previous.paused { try await previous.admin.authorize("Resume local command access to Keydish?") }
                var next = previous
                next.paused.toggle()
                try KeychainStore.configure(next, from: previous)
                refresh()
            } catch { display.error = error.localizedDescription }
        }
    }

    private func remove(_ target: Entry) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await target.permissions.admin.authorize("Permanently remove \(target.name) from Keydish?")
                try KeychainStore.locked { try KeychainStore.remove(target) }
                KeychainStore.notify()
                refresh()
            } catch { display.error = error.localizedDescription }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button(action: changePause) {
                Label(preferences.paused ? "Resume Agents" : "Pause Agents",
                      systemImage: preferences.paused ? "play.circle.fill" : "pause.circle")
            }
            if preferences.paused {
                Text("New command requests are blocked.").foregroundStyle(.orange)
            } else {
                HStack(spacing: 5) {
                    Text("New entries").foregroundStyle(.secondary)
                    Label(preferences.defaults.use.label, systemImage: preferences.defaults.use.symbol)
                }
            }
            Spacer()
            Button {
                display.cancel()
                showingDefaults = true
            } label: { Label("Defaults", systemImage: "slider.horizontal.3") }
            .keyboardShortcut(",")
        }.font(.callout).controlSize(.regular).padding(.horizontal, 18).padding(.vertical, 13)
    }

    @ViewBuilder private var defaultsEditor: some View {
        let previous = preferences
        PermissionEditor(title: "Keydish Defaults", original: previous.defaults, isLogin: false,
                         create: previous.create) { updated, create in
            let needsApproval = try previous.initialized || !KeychainStore.entries().isEmpty
            if needsApproval {
                try await previous.admin.authorize("Change default permissions in Keydish?")
            }
            var requested = previous
            requested.create = create
            requested.defaults = updated
            try KeychainStore.configure(requested, from: previous)
            refresh()
        }
    }

    private func rulesEditor(_ entry: Entry) -> some View {
        PermissionEditor(title: entry.name, original: entry.permissions, isLogin: entry.isLogin) { next, _ in
            try await entry.permissions.admin.authorize("Change permissions for \(entry.name) in Keydish?")
            try KeychainStore.locked {
                let credential = try KeychainStore.load(entry)
                try KeychainStore.save(entry.name, credential, next, replacing: entry)
            }
            KeychainStore.notify()
            refresh()
        }
    }

    @ViewBuilder private var emptyView: some View {
        VStack(spacing: 13) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable().frame(width: 94, height: 94)
            Text("No secrets yet").font(.title2.bold())
            Text("Save a token, a login, or a private key in this Mac’s Keychain.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 330)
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
                TextField("Search by name", text: $search).textFieldStyle(.plain)
                    .onChange(of: search) { display.hide() }
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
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
                        row(entry)
                        if entry != filtered.last { Divider().padding(.leading, 58) }
                    }
                }.background(.background, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 18).padding(.bottom, 16)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !ready {
                ContentUnavailableView("Keydish unavailable", systemImage: "lock.slash")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                emptyView
            } else {
                searchBar
                results
            }
            Divider()
            footer.disabled(!ready)
        }
        .frame(minWidth: 620, minHeight: 365)
        .disabled(busy)
        .onAppear { refresh() }
        .onDisappear { display.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in display.hide() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in display.hide() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.screensDidSleepNotification)) { _ in display.cancel() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.sessionDidResignActiveNotification)) { _ in display.cancel() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: KeychainStore.changed)) { _ in
            display.cancel()
            refresh()
        }
        .sheet(item: $edit) { request in
            Editor(entry: request.entry, defaults: preferences.defaults) { edit = nil; search = ""; refresh() }
        }
        .sheet(item: $configuring) { entry in rulesEditor(entry) }
        .sheet(isPresented: $showingDefaults) { defaultsEditor }
        .alert("Cannot complete request", isPresented: Binding(get: { display.error != nil }, set: { if !$0 { display.error = nil } })) {
            Button("OK") { display.error = nil }
        } message: { Text(display.error ?? "") }
        .alert("Remove this entry?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { target in
            Button("Remove", role: .destructive) {
                remove(target)
            }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("Removing \(target.name) permanently deletes it from this Mac. It stays active at the provider.")
        }
    }

    @ViewBuilder private func row(_ entry: Entry) -> some View {
        let shown = display.visible?.name == entry.name
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: entry.icon).font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.tint).frame(width: 34, height: 34)
                    .background(.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name).font(.system(.body, design: .monospaced).weight(.medium))
                        .lineLimit(1).truncationMode(.middle).help(entry.name)
                    let limits = entry.permissions.summary(login: entry.isLogin)
                    Text(limits.isEmpty ? entry.kind : "\(entry.kind)  ·  \(limits)")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).help(limits)
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: 15)) { time in
                    Button { display.cancel(); configuring = entry } label: {
                        Label(entry.permissions.state(at: time.date), systemImage: entry.permissions.use.symbol)
                    }.help("Edit command access and permissions")
                }
                Button {
                    if shown { display.hide() } else { display.reveal(entry) }
                } label: {
                    let gate = entry.permissions.reveal
                    Label(shown ? "Hide" : (gate == .deny ? "Hidden" : "Reveal"),
                          systemImage: shown || gate == .deny ? "eye.slash" : (gate == .touch ? "touchid" : "lock"))
                }.disabled(display.authenticating || entry.permissions.reveal == .deny)
                    .help("Reveal · \(entry.permissions.reveal.label)")
                Menu {
                    Button("Permissions…") { display.cancel(); configuring = entry }
                    Button("Replace…") { display.cancel(); edit = EditRequest(entry: entry) }
                    Button("Remove…", role: .destructive) { display.cancel(); deleting = entry }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Actions for \(entry.name)")
            }
            if shown, let item = display.visible {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if let username = item.credential.username {
                            Text(verbatim: username)
                            Divider()
                        }
                        Text(verbatim: item.credential.value)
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
