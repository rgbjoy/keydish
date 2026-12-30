import SwiftUI
import AppKit

struct Editor: View {
    @Environment(\.dismiss) private var dismiss
    let entry: Entry?
    let finished: () -> Void
    @State private var rules: Permissions
    @State private var customize = false
    @State private var saving = false

    init(entry: Entry?, defaults: Permissions, finished: @escaping () -> Void) {
        self.entry = entry
        self.finished = finished
        _rules = State(initialValue: entry?.permissions ?? defaults)
    }

    @State private var name = ""
    @State private var login = false
    @State private var username = ""
    @State private var value = ""
    @State private var imported: String?
    @State private var error: String?
    @FocusState private var focused: Field?
    enum Field { case name, username, value }

    private var isLogin: Bool { entry?.isLogin ?? login }
    private var label: String { entry?.name ?? name }
    private var valid: Bool {
        KeychainStore.isValid(label) && !(imported ?? value).isEmpty && (!isLogin || entry != nil || !username.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(entry == nil ? "Add Secret" : "Replace Secret").font(.title2.bold())
            if let entry {
                Text(entry.name).font(.system(.body, design: .monospaced))
            } else {
                Picker("Type", selection: $login) {
                    Text("Secret").tag(false)
                    Text("Login").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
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
            VStack(alignment: .leading, spacing: 6) {
                Text(isLogin ? "Password" : "Secret value").fontWeight(.medium)
                if imported != nil {
                    HStack {
                        Label("File contents ready", systemImage: "doc.badge.checkmark")
                        Spacer()
                        Button("Clear") { imported = nil; focused = .value }
                    }
                } else {
                    HStack {
                        SecureField(isLogin ? "Enter password" : "Enter value", text: $value)
                            .focused($focused, equals: .value)
                        if !isLogin { Button("Import File…", action: importFile) }
                    }
                }
            }
            if entry == nil {
                Divider()
                VStack(alignment: .leading, spacing: 9) {
                    UsePicker(rules: $rules, template: false)
                    let summary = rules.summary(login: isLogin)
                    if !summary.isEmpty && rules.available {
                        Text(summary).font(.callout).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Text("Reveal · \(rules.reveal.label)").foregroundStyle(.secondary)
                        Spacer()
                        Button("More Permissions…") { customize = true }
                    }.font(.callout).controlSize(.regular)
                }
            } else {
                Text("This keeps existing permissions, timers and use counts.").foregroundStyle(.secondary)
            }
            if let error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(entry == nil ? "Save" : "Replace", action: save)
                    .keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .textFieldStyle(.roundedBorder).autocorrectionDisabled().controlSize(.large)
        .padding(24).frame(width: 470)
        .disabled(saving).interactiveDismissDisabled(saving)
        .onChange(of: login) {
            if !login && rules.delivery == .username { rules.delivery = .both }
        }
        .sheet(isPresented: $customize) {
            PermissionEditor(title: "Permissions", original: rules, isLogin: isLogin, draft: true) { next, _ in
                rules = next
            }
        }
        .onAppear { focused = entry == nil ? .name : .value }
        .onDisappear { value = ""; imported = nil; username = "" }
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
                if let entry { try await entry.permissions.admin.authorize("Replace \(entry.name) in Keydish?") }
                try KeychainStore.locked {
                    var user: String?
                    if isLogin {
                        if let entry, username.isEmpty { user = try KeychainStore.load(entry).username }
                        else { user = username }
                    }
                    let item = try Credential(username: user, value: imported ?? value)
                    try KeychainStore.save(label, item, entry?.permissions ?? rules.issued(), replacing: entry)
                }
                KeychainStore.notify()
                value = ""; imported = nil; username = ""
                finished()
            } catch { self.error = error.localizedDescription }
        }
    }
}
