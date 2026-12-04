import FamilyCore
import FamilyData
import SwiftUI

/// What is waiting to be sent, and the changes the server refused because the same
/// record changed somewhere else. For each of those the user chooses a version.
struct SyncView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  @State private var ledger: LocalLedger?
  @State private var sending = false

  var body: some View {
    NavigationStack {
      List {
        if model.ledgerConflicts.isEmpty && model.ledgerPending == 0 {
          Section { Label(L("syncAllSent"), systemImage: "checkmark.circle") }
        }
        if !model.ledgerConflicts.isEmpty {
          Section {
            ForEach(model.ledgerConflicts) { action in conflictRow(action) }
          } header: {
            Text(L("syncConflictSection"))
          } footer: {
            Text(L("syncConflictExplain"))
          }
        }
        if let ledger {
          let waiting = ledger.outbox.filter { $0.status == .pending }
          if !waiting.isEmpty {
            Section(L("syncWaitingSection")) {
              ForEach(waiting) { action in actionLines(action, ledger: ledger) }
            }
          }
        }
        if model.ledgerPending > 0 && model.isOnline {
          Section {
            Button(L("syncSendNow")) { Task { await send() } }.disabled(sending)
          }
        }
      }
      .navigationTitle(L("syncTitle"))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Button(L("done")) { dismiss() } }
      .task(id: model.ledgerVersion) { ledger = await model.currentLedger() }
    }
  }

  private func send() async {
    sending = true
    await model.syncNow()
    sending = false
  }

  @ViewBuilder
  private func conflictRow(_ action: LedgerAction) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if let ledger {
        HStack(alignment: .top, spacing: 16) {
          version(title: L("syncMine"), action: action, ledger: ledger, server: false)
          Divider()
          version(title: L("syncServer"), action: action, ledger: ledger, server: true)
        }
      }
      HStack {
        Button(L("syncKeepMine")) { Task { await model.keepMine(action.id) } }
          .buttonStyle(.borderedProminent)
        Button(L("syncUseServer")) { Task { await model.useServer(action.id) } }
          .buttonStyle(.bordered)
      }
    }
    .padding(.vertical, 4)
  }

  /// One side of a conflict: my rows, or the rows as the server has them now.
  @ViewBuilder
  private func version(title: String, action: LedgerAction, ledger: LocalLedger, server: Bool) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption).foregroundStyle(.secondary)
      ForEach(Array(action.items.enumerated()), id: \.offset) { _, item in
        let gameId = item.gameId ?? item.id
        if server {
          if let line = LedgerReads.line(item, in: ledger.serverGame(gameId)) {
            lines(line)
          } else if item.op == .upsert {
            Text(L("syncServerGone")).font(.subheadline).foregroundStyle(.secondary)
          }
        } else if item.op == .delete {
          Text(L("syncDeleteLine", LedgerReads.line(item, in: ledger.games[gameId])?.title ?? action.label))
            .font(.subheadline)
        } else if let line = LedgerReads.line(item, in: ledger.games[gameId]) {
          lines(line)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func lines(_ line: LedgerReads.Line) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(line.title).font(.subheadline)
      if !line.detail.isEmpty { Text(line.detail).font(.footnote).foregroundStyle(.secondary) }
    }
  }

  /// One line per row the action touches: what it says now, or that it deletes it.
  @ViewBuilder
  private func actionLines(_ action: LedgerAction, ledger: LocalLedger) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(action.items.enumerated()), id: \.offset) { _, item in
        let line = LedgerReads.line(item, in: ledger.games[item.gameId ?? item.id])
        if item.op == .delete {
          Text(L("syncDeleteLine", line?.title ?? action.label)).font(.subheadline)
        } else if let line {
          lines(line)
        }
      }
    }
  }
}
