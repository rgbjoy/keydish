import SwiftUI
import AppKit

struct Editor: View {
    @Environment(\.dismiss) private var dismiss
    let entry: Entry?
    let finished: () -> Void
    let preferences: Preferences
    @State private var project: Project = .global
    @State private var rules: Permissions
    @State private var customize = false
    @State private var saving = false
    @State private var confirmAccess = false

    init(entry: Entry?, preferences: Preferences, finished: @escaping () -> Void) {
        self.entry = entry
        self.finished = finished
        self.preferences = preferences
        _project = State(initialValue: entry?.project ?? .global)
        _rules = State(initialValue: entry?.permissions ?? preferences.rules(for: .global, signing: false))
    }

    @State private var name = ""
    private enum Kind { case secret, login, signing }
    @State private var kind = Kind.secret
    @State private var generate = false
    private var signing: Bool { entry?.signing ?? (kind == .signing) }
    @State private var username = ""
    @State private var value = ""
    @State private var imported: String?
    @State private var error: String?
    @FocusState private var focused: Field?
    enum Field { case name, username, value }

    private var isLogin: Bool { entry?.isLogin ?? (kind == .login) }
    private var label: String { entry?.name ?? name }
    private var valid: Bool {
        KeychainStore.isValid(label) && (generate || signing || !(imported ?? value).isEmpty) && (!isLogin || entry != nil || !username.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(entry == nil ? "Add Secret" : "Replace Secret").font(.title2.bold())
            if let entry {
                Text("\(entry.project.displayPath) / \(entry.name)").font(.system(.body, design: .monospaced))
            } else {
                Picker("Type", selection: $kind) {
                    Text("Secret").tag(Kind.secret)
                    Text("Login").tag(Kind.login)
                    Text("Signing Key").tag(Kind.signing)
                }.pickerStyle(.segmented).labelsHidden()
                HStack {
                    Label(project.displayPath, systemImage: project == .global ? "globe" : "folder")
                        .lineLimit(1).truncationMode(.middle).help(project.description)
                    Spacer()
                    if project != .global { Button("Use Global") { setProject(.global) } }
                    Button("Choose Project…", action: chooseProject)
                }.controlSize(.regular)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Name").fontWeight(.medium)
                    TextField("e.g. appstore.connect", text: $name).focused($focused, equals: .name)
                    Text(!name.isEmpty && !KeychainStore.isValid(name)
                         ? "Start with a lowercase letter or number. Use a–z, 0–9, dot, dash or underscore, up to 64 characters."
                         : "Use a short label without private information.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if isLogin {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Username").fontWeight(.medium)
                    TextField(entry == nil ? "Email or username" : "Leave blank to keep current username", text: $username)
                        .focused($focused, equals: .username)
                }
            }
            if signing {
                Label("Keydish generates an Ed25519 key on this Mac. The private key stays hidden.",
                      systemImage: "signature").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(isLogin ? "Password" : "Secret value").fontWeight(.medium)
                    HStack {
                        if generate || imported != nil {
                            Label(generate ? "Generate on save" : "File contents ready",
                                  systemImage: generate ? "wand.and.stars" : "doc.badge.checkmark")
                            Spacer()
                            Button("Clear") { imported = nil; generate = false; focused = .value }
                        } else {
                            SecureField(isLogin ? "Enter password" : "Enter value", text: $value)
                                .focused($focused, equals: .value)
                            if !isLogin && value.isEmpty {
                                Button("Generate") { generate = true }
                                Button("Import…", action: importFile)
                            }
                        }
                    }
                }
            }
            if entry == nil {
                Divider()
                VStack(alignment: .leading, spacing: 9) {
                    UsePicker(rules: $rules, template: false, signing: signing, compact: true)
                    let summary = rules.summary(login: isLogin)
                    if !summary.isEmpty && rules.available {
                        Text(summary).font(.callout).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        if signing {
                            Label("Signing only", systemImage: "signature")
                        } else {
                            Label("Reveal and copy · \(rules.revealGate.label)", systemImage: rules.revealGate == .touch ? "touchid" : "lock")
                        }
                        Spacer()
                        Button("More Permissions…") { customize = true }
                    }.font(.callout).controlSize(.regular).foregroundStyle(.secondary)
                }
            } else {
                Text(entry?.permissions.trusted == nil ? "This keeps the existing restrictions, timer and use count." :
                        "The next command will need approval again. Other limits stay in place.")
                    .foregroundStyle(.secondary)
            }
            if rules.readGate == .touch {
                Text("Changing enrolled fingerprints can lock this value. Keep a separate recovery method.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(entry == nil ? (signing || generate ? "Generate & Save" : "Save") : "Replace") {
                    if rules.use.silent && rules.program == nil && !rules.consumed &&
                       (rules.deadline ?? .distantFuture) > Date() {
                        confirmAccess = true
                    } else { save() }
                }
                    .keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .textFieldStyle(.roundedBorder).autocorrectionDisabled().controlSize(.large)
        .padding(24).frame(width: 470)
        .disabled(saving).interactiveDismissDisabled(saving)
        .confirmBroadAccess($confirmAccess, onSave: save)
        .onChange(of: kind) {
            imported = nil; generate = false; value = ""; username = ""
            rules = preferences.rules(for: project, signing: signing)
        }
        .sheet(isPresented: $customize) {
            PermissionEditor(title: "Permissions", original: rules, isLogin: isLogin, draft: true, signing: signing) { next, _ in
                rules = next
            }
        }
        .onAppear { focused = entry == nil ? .name : .value }
        .onDisappear { value = ""; imported = nil; username = "" }
    }

    private func setProject(_ next: Project) {
        if next != project {
            project = next
            rules = preferences.rules(for: next, signing: signing)
        }
    }

    private func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Choose Project"
        panel.message = "Use the nearest Git project or the selected folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { setProject(try Project.at(url.path)) }
        catch { self.error = "Cannot open that project." }
    }

    private func importFile() {
        let picker = NSOpenPanel()
        picker.message = "Choose a UTF-8 text file up to 12 KiB. The original file stays in place."
        picker.prompt = "Import"
        picker.allowsMultipleSelection = false
        picker.canChooseDirectories = false
        guard picker.runModal() == .OK, let url = picker.url else { return }
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw KeydishError("Choose a regular file.")
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let text = try Command.read(file)
            try Credential.validate(text, limit: 12 * 1024)
            value = ""
            imported = text
            error = nil
        } catch { self.error = (error as? KeydishError)?.message ?? "Could not read this file." }
    }

    private func save() {
        guard valid else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                let context = try await entry?.permissions.admin.authorizedContext(
                    "Replace \(label) in \(project.displayPath)?")
                defer { context?.invalidate() }
                let saved = try KeychainStore.locked {
                    var user: String?
                    if isLogin {
                        if let entry, username.isEmpty { user = try KeychainStore.load(entry, context: context).username }
                        else { user = username }
                    }
                    if entry == nil {
                        guard try KeychainStore.preferences() == preferences else { throw KeychainStore.conflict }
                        if let root = project.root, try Project.at(root) != project { throw KeychainStore.conflict }
                    }
                    let item = try signing || generate ? LocalKeys.generate(signing: signing) :
                        Credential(username: user, value: imported ?? value)
                    return try KeychainStore.save(label, item, entry?.permissions ?? rules.issued(), replacing: entry, project: project)
                }
                Activity.record(entry != nil ? "Replace" : signing || generate ? "Generate" : "Add",
                                name: label, project: project, entryID: saved.activityID)
                KeychainStore.notify()
                value = ""; imported = nil; username = ""
                finished()
            } catch {
                Activity.record(entry != nil ? "Replace" : signing || generate ? "Generate" : "Add",
                                name: label, project: project, entryID: entry?.activityID, error: error)
                self.error = error.localizedDescription
            }
        }
    }
}
