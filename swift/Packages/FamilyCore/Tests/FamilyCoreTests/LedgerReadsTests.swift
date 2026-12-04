import FamilyCore
import Foundation
import Testing

@Suite struct LedgerReadsTests {
  private let game = FamilyGame(
    id: "g", name: "Catan", type: .other, description: "d", createdBy: "a",
    members: [GameMember(id: "m", userId: "a", email: "ana@x.com")],
    matches: [
      GameMatch(
        id: "x", playedAt: .now,
        scores: [
          MatchScore(userId: "a", email: "ana@x.com", points: 3), MatchScore(userId: "b", email: "ben@x.com", points: 9),
        ])
    ])

  @Test func aMatchLineListsScoresHighestFirst() {
    let line = LedgerReads.line(LedgerItem(entity: .match, op: .upsert, id: "x"), in: game)
    #expect(line == LedgerReads.Line(title: "Catan", detail: "ben 9, ana 3"))
  }

  @Test func aVersionWithoutTheRowHasNoLine() {
    #expect(LedgerReads.line(LedgerItem(entity: .match, op: .upsert, id: "zzz"), in: game) == nil)
    #expect(LedgerReads.line(LedgerItem(entity: .game, op: .upsert, id: "g"), in: nil) == nil)
  }

  @Test func gameAndMemberLines() {
    #expect(LedgerReads.line(LedgerItem(entity: .game, op: .upsert, id: "g"), in: game)?.detail == "d")
    #expect(LedgerReads.line(LedgerItem(entity: .member, op: .delete, id: "m"), in: game)?.detail == "ana@x.com")
  }
}
