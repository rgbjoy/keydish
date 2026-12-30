import AppKit
import SwiftUI
import LocalAuthentication

extension Gate {
    @MainActor func authorize(_ reason: String) async throws {
        let context = try context()
        defer { context.invalidate() }
        guard try await context.evaluatePolicy(policy, localizedReason: reason) else {
            throw denied("The change was not approved.")
        }
    }
}

struct UsePicker: View {
    @Binding var rules: Permissions
    let template: Bool
    var body: some View {
        Picker("Agent access", selection: $rules.use) {
            ForEach(UseMode.allCases, id: \.self) { mode in
                Label(mode.label, systemImage: mode.symbol).tag(mode)
            }
        }
        if rules.use == .ask {
            GatePicker(title: "Approve each run with", selection: $rules.approval, options: [.touch, .mac])
        }
        if rules.use == .timed {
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
    let title: String
    let original: Permissions
    let isLogin: Bool
    let isTemplate: Bool
    let draft: Bool
    let initialCreate: Gate
    let save: (Permissions, Gate) async throws -> Void
    @State private var rules: Permissions
    @State private var create: Gate
    @State private var restart = false
    @State private var saving = false
    @State private var error: String?

    init(title: String, original: Permissions, isLogin: Bool, draft: Bool = false,
         create: Gate? = nil, save: @escaping (Permissions, Gate) async throws -> Void) {
        self.title = title
        self.original = original
        self.isLogin = isLogin
        self.draft = draft
        self.isTemplate = create != nil
        self.initialCreate = create ?? .deny
        self.save = save
        _rules = State(initialValue: original)
        _create = State(initialValue: create ?? .deny)
    }

    private var renewing: Bool {
        restart || original.use != rules.use || (rules.use == .timed && original.minutes != rules.minutes)
    }

    private var dirty: Bool { restart || rules != original || initialCreate != create }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.title2.bold()).lineLimit(1).truncationMode(.middle).help(title)
                Text(isTemplate ? "Defaults apply to new entries. The rule for adding entries takes effect immediately." :
                     "Choose what local commands can do with this entry.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 22).padding(.top, 20)
            Form {
                if isTemplate {
                    Section("New entries") {
                        GatePicker(title: "Let commands add entries", selection: $create)
                    }
                }
                Section("Command access") {
                    UsePicker(rules: $rules, template: isTemplate)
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
                if rules.available {
                    Section("Limits") {
                        Toggle("Show name in command listings", isOn: $rules.listed)
                        if !rules.listed {
                            Text("A command that knows the name can still request it. Choose App only to block commands.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Picker("Share with commands", selection: $rules.delivery) {
                            ForEach(Delivery.allCases.filter { $0 != .username || (isLogin && !isTemplate) }, id: \.self) {
                                Text($0.label).tag($0)
                            }
                        }
                        if (isLogin || isTemplate) && [.environment, .both].contains(rules.delivery) {
                            Toggle("Allow username variables for logins", isOn: $rules.shareUsername)
                        }
                        restriction("Executable", path: rules.program?.path, directory: false)
                        restriction("Working folder", path: rules.folder, directory: true)
                        Text("A folder includes its subfolders. A program must match the selected file and its contents. These checks cannot verify the calling agent or restrict what a program does next.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Section("Changes by commands") {
                        GatePicker(title: "Replace value", selection: $rules.replace)
                        GatePicker(title: "Remove entry", selection: $rules.remove)
                        Text("These are separate from use limits. Commands cannot change permissions.")
                            .foregroundStyle(.secondary).font(.caption)
                    }
                }
                Section("In the Mac app") {
                    GatePicker(title: "Reveal value", selection: $rules.reveal, options: [.touch, .mac, .deny])
                    Text("Mac authentication accepts your password or a supported unlock method. Touch ID only requires a fingerprint. You must authenticate to change saved rules.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).padding(.horizontal, 20).padding(.bottom, 8) }
            Divider()
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(draft ? "Apply" : "Save Changes", action: commit)
                    .keyboardShortcut(.defaultAction).disabled(!dirty)
            }.controlSize(.large).padding(16)
        }
        .frame(width: 520, height: 600)
        .disabled(saving).interactiveDismissDisabled(saving)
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

    private func commit() {
        saving = true
        let proposed = rules, renew = renewing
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
                try (draft ? next.issued() : next).validate(template: isTemplate)
                try await save(next, create)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
