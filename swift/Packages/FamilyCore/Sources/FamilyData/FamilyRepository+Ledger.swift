import FamilyCore
import Foundation
import Supabase

/// Supabase side of the offline sync: reads every game, and sends one `LedgerAction`
/// through `fg_apply_action`.
extension FamilyRepository: LedgerRemote {
  private struct ApplyResponse: Decodable {
    var status: String
    var conflicts: [String]?
    /// Row id to the updated_at the server gave it (microseconds, UTC).
    var updatedAt: [String: String]?
  }

  /// The JSON array the RPC reads as `p_items`. Versions go out at millisecond precision
  /// (see `LedgerDates.version`), and `gameId` stays on the device.
  static func itemsPayload(_ items: [LedgerItem]) throws -> AnyJSON {
    let prepared = items.map { item -> LedgerItem in
      var item = item
      item.base = item.base.map(LedgerDates.version)
      item.gameId = nil
      return item
    }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .custom { date, enc in
      var c = enc.singleValueContainer()
      try c.encode(LedgerDates.string(date))
    }
    let data = try encoder.encode(prepared)
    return try JSONDecoder().decode(AnyJSON.self, from: data)
  }

  public func pullLedger() async throws -> [FamilyGame] {
    try await remoteGames()
  }

  public func apply(_ action: LedgerAction) async throws -> ApplyOutcome {
    do {
      let response: ApplyResponse = try await client.rpc(
        "fg_apply_action",
        params: [
          "p_action_id": AnyJSON.string(action.id.uuidString.lowercased()),
          "p_items": try Self.itemsPayload(action.items),
        ]
      ).execute().value
      switch response.status {
      case "applied":
        return .applied(stamps: (response.updatedAt ?? [:]).compactMapValues { parseTimestamp($0) })
      case "duplicate": return .duplicate
      case "conflict": return .conflict(ids: response.conflicts ?? [])
      default: throw GamesError("unexpected")
      }
    } catch let error as PostgrestError where Self.isRefusal(error) {
      // The server will never accept this action (for example the user was removed from the
      // game meanwhile). Leaving it in the queue would block every later action, so it goes to
      // the sync screen, where the user drops it.
      FamilyLog.error("action refused by the server: \(error.code ?? "-") \(error.message)")
      return .conflict(ids: action.items.map(\.id))
    }
  }

  /// Errors that retrying cannot fix: a raised domain code, a permission or a data error.
  static func isRefusal(_ error: PostgrestError) -> Bool {
    guard let code = error.code else { return false }
    return code == "P0001" || code == "42501" || code.hasPrefix("22") || code.hasPrefix("23")
  }
}
