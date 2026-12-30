import AppKit
import SwiftUI
import LocalAuthentication

extension Gate {
    @MainActor func authorizedContext(_ reason: String) async throws -> LAContext {
        let context = try context()
        do {
            guard try await context.evaluatePolicy(policy, localizedReason: reason) else {
                throw denied("The change was not approved.")
            }
            return context
        } catch {
            context.invalidate()
            throw error
        }
    }

    @MainActor func authorize(_ reason: String) async throws {
        try await authorizedContext(reason).invalidate()
    }
}

struct UsePicker: View {
    @Binding var rules: Permissions
    let template: Bool
    var signing = false
    var compact = false
    var global: UseMode?
    var body: some View {
        Picker(template ? "Project entries" : "Access", selection: $rules.use) {
            ForEach(UseMode.allCases.filter { !signing || $0 == .ask || $0 == .blocked }, id: \.self) { mode in
                Label(mode.label, systemImage: mode.symbol).tag(mode)
            }
        }
        if !compact && (rules.use == .ask || rules.use == .trusted || global == .ask || global == .trusted) {
            GatePicker(title: "Approve with", selection: $rules.approval, options: [.touch, .mac])
        }
        if rules.use == .timed || global == .timed {
            Picker("Duration", selection: $rules.minutes) {
                Text("5 minutes").tag(5)
                Text("15 minutes").tag(15)
                Text("1 hour").tag(60)
                Text("8 hours").tag(480)
                Text("24 hours").tag(1440)
            }
        }
        Text(rules.use.explanation + (template && rules.use == .timed ? " Each timer starts when the entry is added." : ""))
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    func confirmBroadAccess(_ presented: Binding<Bool>, onSave: @escaping () -> Void) -> some View {
        alert("Allow any program without further approval?", isPresented: presented) {
            Button("Cancel", role: .cancel) {}
            Button("Allow Access", role: .destructive, action: onSave)
        } message: {
            Text("Any process running as you can use this access within its limits. The receiving program can save or send the value. To narrow access, choose an executable in Permissions.")
        }
    }
}

struct GatePicker: View {
    let title: String
    @Binding var selection: Gate
    var options: [Gate] = Gate.allCases
    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.self) { policy in Text(policy.label).tag(policy) }
        }
    }
}

struct PermissionEditor: View {
    @Environment(\.dismiss) private var dismiss
    #if KEYDISH_UPDATES && !KEYDISH_TESTS
    @EnvironmentObject private var app: AppDelegate
    #endif
    let title: String
    let original: Permissions
    let isLogin: Bool
    let isTemplate: Bool
    let draft: Bool
    let initial: Preferences?
    let signing: Bool
    let revision: UUID?
    let save: (Permissions, Preferences) async throws -> Void
    @State private var rules: Permissions
    @State private var settings: Preferences
    @State private var restart = false
    @State private var confirmAccess = false
    @State private var saving = false
    @State private var error: String?
    @AppStorage("highlightMenuKey") private var highlightMenuKey = true

    init(title: String, original: Permissions, isLogin: Bool, draft: Bool = false,
         settings: Preferences? = nil, signing: Bool = false, revision: UUID? = nil,
         save: @escaping (Permissions, Preferences) async throws -> Void) {
        self.title = title
        self.original = original
        self.isLogin = isLogin
        self.draft = draft
        self.isTemplate = settings != nil
        self.initial = settings
        self.signing = signing
        self.revision = revision
        self.save = save
        var proposed = original
        if signing { proposed.restrictToSigning() }
        _rules = State(initialValue: proposed)
        _settings = State(initialValue: settings ?? Preferences())
    }

    private var renewing: Bool {
        restart || original.use != rules.use || (rules.use == .timed && original.minutes != rules.minutes)
    }

    private var dirty: Bool { restart || rules != original || (initial != nil && settings != initial) }

    @ViewBuilder private func remembered(_ grant: CommandGrant) -> some View {
        if let scope = grant.scope, let expires = grant.expires, let revision {
            TimelineView(.periodic(from: .now, by: 5)) { time in
                let active = grant.active(revision: revision, at: time.date)
                Text(active ? "No further unlock needed until \(expires.formatted(date: .omitted, time: .standard))" :
                        "Approval ended. The next request needs review.")
                    .foregroundStyle(active ? Color.orange : Color.secondary)
            }
            LabeledContent("Program") { Text(verbatim: grant.path).textSelection(.enabled) }
            LabeledContent("Folder") { Text(verbatim: scope.folder).textSelection(.enabled) }
            LabeledContent("Parent process") { Text(verbatim: "PID \(scope.parent.pid)") }
            LabeledContent("Request") {
                let arguments = scope.argumentCount == 1 ? "1 argument" : "\(scope.argumentCount) arguments"
                let variables = scope.variableCount == 1 ? "1 variable" : "\(scope.variableCount) variables"
                Text(verbatim: "\(arguments) · \(variables)\(scope.usesInput ? " · stdin" : "")")
            }
            Text("Arguments stay private. Only the same parent process can repeat the exact command. Changes to project scripts or dependencies may change what it does.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Previous approval ended. Approve again to remember this command for 15 minutes.")
        }
        Button("Forget Command…") {
            var revoked = original
            revoked.trusted = nil
            commit(revoked)
        }.disabled(dirty)
        Text(dirty ? "Saving these changes also forgets the command." :
            "Authenticate to revoke access immediately. The next request will need approval.")
            .font(.caption).foregroundStyle(.secondary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(title).font(.title2.bold()).lineLimit(1).truncationMode(.middle).help(title)
                    #if KEYDISH_UPDATES && !KEYDISH_TESTS
                    if isTemplate {
                        Spacer()
                        Menu {
                            UpdateMenu(updates: app.updates)
                        } label: {
                            Label("Updates", systemImage: "arrow.triangle.2.circlepath")
                        }.fixedSize()
                    }
                    #endif
                }
                Text(isTemplate ? "Set permissions for new entries. Saving changes ends remembered approvals and immediately updates what commands can create." :
                     signing ? "Only signatures and the public key can leave Keydish." : "Choose what local commands can do with this entry.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 12)
            Form {
                if isTemplate {
                    Section("Activity") {
                        Toggle("Highlight the menu bar key when used", isOn: $highlightMenuKey)
                        AccessNotificationToggle()
                        Text("Activity settings take effect immediately.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section("What commands can create") {
                        GatePicker(title: "Generate locally", selection: $settings.generate)
                        GatePicker(title: "Store an existing value", selection: $settings.create)
                    }
                }
                Section(isTemplate ? "Default command access" : "Command access") {
                    if isTemplate {
                        Picker("Global entries", selection: $settings.globalUse) {
                            ForEach(UseMode.allCases, id: \.self) { mode in Text(mode.label).tag(mode) }
                        }
                        if settings.globalUse.silent {
                            Text(settings.globalUse.explanation).font(.caption).foregroundStyle(.orange)
                        }
                    }
                    if signing && original.use.silent {
                        Text("Automatic signing is blocked. Save to protect this same key with a fresh approval for each signature.")
                            .foregroundStyle(.orange)
                    }
                    UsePicker(rules: $rules, template: isTemplate, signing: signing,
                              global: isTemplate ? settings.globalUse : nil)
                    if rules.use == .trusted, let grant = rules.trusted {
                        remembered(grant)
                    } else if rules.trusted == nil && original.trusted != nil {
                        Text("Save changes to forget the command.").foregroundStyle(.orange)
                    }
                    if !isTemplate && !draft && original.use == rules.use {
                        if rules.use == .timed, let end = original.deadline {
                            Toggle("Restart the timer on save", isOn: $restart)
                            Text(renewing ? "The new duration starts when you save." :
                                 "Original cutoff · \(end.formatted(date: .abbreviated, time: .standard))")
                                .foregroundStyle(.secondary).font(.caption)
                        } else if rules.use == .once && original.consumed {
                            Toggle("Grant one more run", isOn: $restart)
                        }
                    }
                }
                if rules.available || (isTemplate && settings.globalUse != .blocked) {
                    Section("Limits") {
                        Toggle("Show name in command listings", isOn: $rules.listed)
                        if !rules.listed {
                            Text("A command that knows the name can still request it. Choose App only to block commands.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !signing {
                            Picker("Share with commands", selection: $rules.delivery) {
                                ForEach(Delivery.allCases.filter { $0 != .username || (isLogin && !isTemplate) }, id: \.self) {
                                    Text($0.label).tag($0)
                                }
                            }
                            if (isLogin || isTemplate) && [.environment, .both].contains(rules.delivery) {
                                Toggle("Allow username variables for logins", isOn: $rules.shareUsername)
                            }
                            restriction("Executable", path: rules.program?.path, directory: false)
                        }
                        restriction("Working folder", path: rules.folder, directory: true)
                        Text(signing ? "The working folder limit includes subfolders." : "A folder includes subfolders. A program must match the selected path and contents. These checks cannot identify the calling agent.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Section("Changes by commands") {
                        if !signing { GatePicker(title: "Replace value", selection: $rules.replace) }
                        GatePicker(title: "Remove entry", selection: $rules.remove,
                                   options: signing ? [.deny, .touch, .mac] : Gate.allCases)
                        Text("These are separate from use limits. Commands cannot change permissions.")
                            .foregroundStyle(.secondary).font(.caption)
                    }
                }
                if !isTemplate && rules.readGate == .touch {
                    Text("Changing enrolled fingerprints can make this value inaccessible. Keep a separate recovery method.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !signing {
                    Section("In the Mac app") {
                        GatePicker(title: "Reveal and copy", selection: $rules.reveal, options: [.touch, .mac, .deny])
                        Text(rules.revealGate != rules.reveal ? "Touch ID is also required by the command approval rule." :
                             "Mac authentication accepts your password or a supported unlock method. Saved rules require authentication to change.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).padding(.horizontal, 20).padding(.bottom, 8) }
            Divider()
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(draft ? "Apply" : "Save Changes") {
                    if !draft && rules.program == nil && (rules.use.silent || (isTemplate && settings.globalUse.silent)) {
                        confirmAccess = true
                    } else { commit(rules) }
                }
                    .keyboardShortcut(.defaultAction).disabled(!dirty)
            }.controlSize(.large).padding(16)
        }
        .frame(width: 520, height: 600)
        .disabled(saving).interactiveDismissDisabled(saving)
        .confirmBroadAccess($confirmAccess) { commit(rules) }
    }

    private func restriction(_ label: String, path: String?, directory: Bool) -> some View {
        HStack {
            Text(label)
            Spacer()
            if let path {
                Text(path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(path)
                Button {
                    if directory { rules.folder = nil } else { rules.program = nil }
                } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).help("Clear restriction")
            } else {
                Text("Any").foregroundStyle(.secondary)
            }
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = directory
                panel.canChooseFiles = !directory
                panel.allowsMultipleSelection = false
                panel.prompt = "Choose"
                panel.message = directory ? "Choose a working folder and its subfolders." :
                    "Choose the command executable. Press ⇧⌘G to enter a path such as /usr/bin/git."
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do {
                    if directory { rules.folder = try canonical(url.path) }
                    else { rules.program = try Program(url.path) }
                    error = nil
                } catch { self.error = (error as? KeydishError)?.message ?? "Cannot use the selected path." }
            }
        }
    }

    private func commit(_ proposed: Permissions) {
        saving = true
        let renew = renewing
        Task { @MainActor in
            defer { saving = false }
            do {
                var next = proposed
                if isTemplate || draft {
                    next.deadline = nil
                    next.consumed = false
                } else if renew {
                    next = next.issued()
                }
                if next != original { next.trusted = nil }
                if signing { next.restrictToSigning() }
                try (draft ? next.issued() : next).validate(template: isTemplate, signing: signing)
                try await save(next, settings)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
