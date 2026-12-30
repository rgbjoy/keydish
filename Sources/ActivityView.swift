import SwiftUI

struct ActivityView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var events: [Activity] = []
    @State private var failed = false

    private func refresh() {
        do {
            events = try KeychainStore.activity()
            failed = false
        } catch { failed = true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Recent Activity").font(.title2.bold())
                    Text("Up to 50 events on this Mac. Launched means the program started.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(20)
            Divider()
            if failed || events.isEmpty {
                ContentUnavailableView(failed ? "Activity unavailable" : "No activity yet",
                                       systemImage: "clock.arrow.circlepath")
            } else {
                List(events) { event in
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
                            Text(event.result)
                            Text(event.date, format: .dateTime.month().day().hour().minute().second())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.vertical, 5)
                }.listStyle(.plain)
            }
        }
        .frame(width: 560, height: 450)
        .onAppear { refresh() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Activity.changed)) { _ in refresh() }
    }
}
