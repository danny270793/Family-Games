import FamilyCore
import Foundation
import Supabase
import Testing

@testable import FamilyData

@Suite struct RemotePayloadTests {
  private func payload(_ item: LedgerItem) throws -> [String: AnyJSON] {
    guard case .array(let items) = try FamilyRepository.itemsPayload([item]), case .object(let first) = items.first else {
      throw CocoaError(.coderInvalidValue)
    }
    return first
  }

  @Test func theBaseGoesOutAsMillisecondsTheServerHas() throws {
    for ms in 0..<1000 {
      let raw = "2026-12-03T19:16:37.\(String(format: "%03d", ms))827+00:00"
      let date = try #require(parseTimestamp(raw))
      let item = LedgerItem(entity: .game, op: .delete, id: "x", base: date)
      guard case .string(let sent) = try payload(item)["base"] else { Issue.record("no base"); return }
      #expect(sent == String(raw.prefix(23)) + "Z")
    }
  }

  @Test func theGameIdStaysOnTheDevice() throws {
    let item = LedgerItem(entity: .match, op: .delete, id: "x", gameId: "g")
    let sent = try payload(item)
    #expect(sent["gameId"] == nil)
    #expect(sent["entity"] == .string("match"))
    #expect(sent["op"] == .string("delete"))
  }

  @Test func aMatchRowSendsItsScoresAsAnArrayOfObjects() throws {
    let built = try LedgerBuilders.saveMatch(
      game: FamilyGame(
        id: "g", name: "G", type: .other, description: "", createdBy: "u",
        members: [GameMember(id: "1", userId: "a", email: "a@x"), GameMember(id: "2", userId: "b", email: "b@x")],
        matches: []),
      matchId: nil, newId: "m", playedAt: Date(timeIntervalSince1970: 1_800_000_000),
      drafts: [ScoreDraft(userId: "a", points: 4), ScoreDraft(userId: "b", points: 2)], now: .now)
    let sent = try payload(built.action.items[0])
    guard case .object(let row) = sent["row"], case .array(let scores) = row["scores"],
      case .object(let first) = scores.first
    else { Issue.record("shape"); return }
    #expect(scores.count == 2)
    #expect(first["user_id"] == .string("a"))
    #expect(first["points"] == .integer(4))
    guard case .string(let playedAt) = row["played_at"] else { Issue.record("played_at"); return }
    #expect(playedAt.count == 19)
  }

  @Test func onlyPermanentServerErrorsAreRefusals() {
    func err(_ code: String?) -> PostgrestError { PostgrestError(code: code, message: "m") }
    #expect(FamilyRepository.isRefusal(err("P0001")))
    #expect(FamilyRepository.isRefusal(err("42501")))
    #expect(FamilyRepository.isRefusal(err("23505")))
    #expect(!FamilyRepository.isRefusal(err("PGRST301")))
    #expect(!FamilyRepository.isRefusal(err(nil)))
  }
}
