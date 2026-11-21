import SwiftUI
import WhoNeedsSleepCore

/// The History window: the session log's lid-closed sessions, newest first,
/// one row each, with the same text `wns log` prints. It reads the log when
/// it opens and again whenever a session is recorded while it's open.
struct HistoryView: View {
    static let windowID = "history"

    let model: AppModel
    /// Nil until the first read.
    @State private var history: Result<[HistoryRow], JournalError>?

    var body: some View {
        content
            .frame(minWidth: 760, minHeight: 220)
            .task(id: model.sessionsRecorded) {
                history = Result { () throws(JournalError) in try model.history().sessions.map { $0.row() } }
            }
    }

    @ViewBuilder private var content: some View {
        switch history {
        case nil:
            Color.clear
        case .failure:
            ContentUnavailableView {
                Label("Can't Show the History", systemImage: "exclamationmark.triangle")
            } description: {
                Text("\(Self.sentence(SessionHistory.unreadable)). A new one starts when the next lid-closed session is recorded.")
            }
        case .success(let rows) where rows.isEmpty:
            ContentUnavailableView {
                Label(SessionHistory.empty, systemImage: "moon.zzz")
            } description: {
                Text("Each lid-closed session is listed here when it ends.")
            }
        case .success(let rows):
            table(rows)
        }
    }

    private func table(_ rows: [HistoryRow]) -> some View {
        Table(rows) {
            TableColumn("Start", value: \.start)
                .width(min: 110, ideal: 120)
            TableColumn("End", value: \.end)
                .width(min: 50, ideal: 60)
            TableColumn("Arming Reason") { row in
                cell(row.armingReason)
            }
            .width(min: 120, ideal: 200)
            TableColumn("Disarm Reason") { row in
                cell(row.disarmReason)
            }
            .width(min: 140, ideal: 280)
            TableColumn("Battery Used", value: \.batteryUsed)
                .width(min: 80, ideal: 120)
            TableColumn("Peak Thermal", value: \.peakThermal)
                .width(min: 60, ideal: 80)
            TableColumn("Network") { row in
                cell(row.network)
            }
            .width(min: 100, ideal: 160)
            TableColumn("Notes", value: \.notes)
                .width(min: 60, ideal: 120)
        }
    }

    /// "the session log can't be read" as a sentence.
    private static func sentence(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    /// A long field, shown whole in its tooltip when the column cuts it off.
    private func cell(_ text: String) -> some View {
        Text(text)
            .help(text)
    }
}
