import AppKit
import SwiftUI

struct EntryDetails: View {
    enum Mode {
        case rename, move, details

        var title: String {
            switch self {
            case .rename: "Rename"
            case .move: "Move to Project"
            case .details: "Notes & Reminder"
            }
        }

        var action: String {
            switch self {
            case .rename: "Rename"
            case .move: "Move"
            case .details: "Edit details"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    let entry: Entry
    let mode: Mode
    let finished: (Entry) -> Void

    @State private var name: String
    @State private var project: Project
    @State private var note: String
    @State private var remind: Bool
    @State private var date: Date
    @State private var saving = false
    @State private var confirmAccess = false
    @State private var error: String?
    @FocusState private var focused: Bool

    init(entry: Entry, mode: Mode, finished: @escaping (Entry) -> Void) {
        self.entry = entry
        self.mode = mode
        self.finished = finished
        _name = State(initialValue: entry.name)
        _project = State(initialValue: entry.project)
        _note = State(initialValue: entry.note ?? "")
        _remind = State(initialValue: entry.rotationDate != nil)
        _date = State(initialValue: entry.rotationDate ?? Calendar.current.date(byAdding: .day, value: 90, to: Date()) ?? Date())
    }

    private var cleanedNote: String? {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private var rotationDate: Date? { remind ? Calendar.current.startOfDay(for: date) : nil }

    private var valid: Bool {
        switch mode {
        case .rename: name != entry.name && KeychainStore.isValid(name)
        case .move: project != entry.project
        case .details: Entry.validNote(note) && (cleanedNote != entry.note || rotationDate != entry.rotationDate)
        }
    }

    private var change: EntryChange {
        switch mode {
        case .rename: .rename(name)
        case .move: .move(project)
        case .details: .details(note: cleanedNote, rotationDate: rotationDate)
        }
    }

    private var reason: String {
        switch mode {
        case .rename: "Rename \(entry.name) to \(name) in \(entry.project.displayPath)?"
        case .move: "Move \(entry.name) from \(entry.project.displayPath) to \(project.displayPath)?"
        case .details: "Save details for \(entry.name) in \(entry.project.displayPath)?"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(mode.title).font(.title2.bold())
                Text(verbatim: "\(entry.project.displayPath) / \(entry.name)")
                    .font(.system(.body, design: .monospaced)).lineLimit(2).truncationMode(.middle)
                    .help(entry.project.description + " / " + entry.name)
            }
            switch mode {
            case .rename: renameFields
            case .move: moveFields
            case .details: detailFields
            }
            if entry.permissions.trusted != nil {
                Label("Saving forgets the remembered command.", systemImage: "hand.raised")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(mode == .details ? "Save Changes" : mode.action) {
                    let rules = entry.permissions
                    if mode == .move && rules.use.silent && !rules.consumed && rules.program == nil &&
                        (rules.deadline ?? .distantFuture) > Date() {
                        confirmAccess = true
                    } else { save() }
                }
                .keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(24).frame(width: 470)
        .textFieldStyle(.roundedBorder).autocorrectionDisabled().controlSize(.large)
        .disabled(saving).interactiveDismissDisabled(saving)
        .confirmBroadAccess($confirmAccess, onSave: save)
        .onAppear { focused = mode != .move }
    }

    private var renameFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("New name").fontWeight(.medium)
            TextField("New name", text: $name).focused($focused)
            Text(KeychainStore.isValid(name)
                 ? "The value and limits stay the same. Update any commands that use the old name."
                 : "Start with a lowercase letter or digit. Use a–z, 0–9, dot, dash or underscore, up to 64 characters.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var moveFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Destination").fontWeight(.medium)
            Label(project.displayPath, systemImage: project == .global ? "globe" : "folder")
                .lineLimit(3).truncationMode(.middle).help(project.description)
            HStack {
                Button("Choose Project…", action: chooseProject)
                if project != .global {
                    Button("Use Global") { project = .global; error = nil }
                }
            }.controlSize(.regular)
            Group {
                if project == entry.project {
                    Text("Choose the new folder to reconnect a project that moved or changed names.")
                } else if project == .global {
                    Text("Commands from any project can request this entry with --global. Update commands that used its old location.")
                } else {
                    Text("Only commands in the selected project can request this entry. Update commands that used its old location.")
                }
                Text("Access rules, timers and any folder restriction stay the same.")
                if let folder = entry.permissions.folder {
                    Text(verbatim: "Allowed folder · " + folder).lineLimit(2).truncationMode(.middle).help(folder)
                }
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var detailFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Notes").fontWeight(.medium)
            TextField("What is this key for?", text: $note, axis: .vertical).lineLimit(3...5).focused($focused)
            HStack(alignment: .firstTextBaseline) {
                Text("Notes are visible without unlocking. Keep secrets out.")
                Spacer()
                Text("\(note.utf8.count)/\(Entry.noteLimit) bytes").monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary)
            if !Entry.validNote(note) {
                Text("Use plain text up to \(Entry.noteLimit) bytes.").font(.callout).foregroundStyle(.red)
            }
            Divider().padding(.vertical, 6)
            Toggle("Remind me to rotate this key", isOn: $remind)
            if remind {
                DatePicker("Reminder date", selection: $date, displayedComponents: .date)
                Text("Keydish marks the entry when it’s due. Allow Mac notifications for a reminder.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose Project"
        panel.message = "Use the nearest Git project or the selected folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            project = try Project.at(url.path)
            error = nil
        } catch { self.error = "Cannot open that project." }
    }

    private func save() {
        guard valid, !saving else { return }
        saving = true
        error = nil
        let request = change, prompt = reason
        Task { @MainActor in
            defer { saving = false }
            do {
                let context = try await entry.permissions.admin.authorizedContext(prompt)
                defer { context.invalidate() }
                let saved = try KeychainStore.change(entry, request, context: context)
                Activity.record(mode.action, name: saved.name, project: saved.project, entryID: saved.activityID)
                finished(saved)
            } catch {
                Activity.record(mode.action, name: entry.name, project: entry.project, entryID: entry.activityID, error: error)
                self.error = error.localizedDescription
            }
        }
    }
}
