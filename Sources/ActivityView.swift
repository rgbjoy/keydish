import SwiftUI

struct ActivityView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var events: [Activity] = []
    @State private var failed = false
    @State private var search = ""
    @FocusState private var searching: Bool
    let entry: Entry?

    init(entry: Entry? = nil) { self.entry = entry }

    private func refresh() {
        do {
            let history = try KeychainStore.activity()
            if let entry { events = history.filter { $0.matches(entry) } }
            else { events = history }
            failed = false
        } catch { events = []; failed = true }
    }

    var body: some View {
        let matches = search.isEmpty ? events : events.filter { $0.contains(search) }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: entry.map { "Activity · " + $0.name } ?? "Recent Activity")
                            .font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: entry?.project.activityLabel ?? "Up to 50 events on this Mac. Launched means the program started.")
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search names, projects, programs or results", text: $search)
                        .textFieldStyle(.plain).focused($searching)
                    if !search.isEmpty {
                        Button { search = ""; searching = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            }.padding(18)
            Divider()
            if failed || events.isEmpty {
                ContentUnavailableView(failed ? "Activity unavailable" : "No recent activity",
                                       systemImage: "clock.arrow.circlepath")
            } else if matches.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                List(matches) { event in
                    HStack(spacing: 12) {
                        let allowed = event.result == "Allowed" || event.result == "Launched"
                        Image(systemName: allowed ? "checkmark.circle" : "hand.raised")
                            .foregroundStyle(allowed ? Color.green : Color.orange)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: "\(event.action) · \(event.name)").fontWeight(.medium)
                            Text(verbatim: "\(event.project) · \(event.program)").foregroundStyle(.secondary)
                        }.lineLimit(1).truncationMode(.middle)
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(verbatim: event.resultLabel)
                            Text(event.date, format: .dateTime.month().day().hour().minute().second())
                                .font(.caption).foregroundStyle(.secondary)
                        }.fixedSize()
                    }.padding(.vertical, 5)
                }.listStyle(.plain)
            }
        }
        .frame(width: 560, height: 450)
        .onAppear { refresh(); searching = true }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Activity.changed)) { _ in refresh() }
    }
}
