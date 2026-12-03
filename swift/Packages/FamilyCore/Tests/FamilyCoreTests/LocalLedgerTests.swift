import FamilyCore
import Foundation
import Testing

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let t1 = Date(timeIntervalSince1970: 1_800_000_100)

private func member(_ id: String, _ user: String) -> GameMember { GameMember(id: id, userId: user, email: "\(user)@x.com") }

private func game(_ id: String = "g", name: String = "Catan", matches: [GameMatch] = [], stamp: Date? = t0) -> FamilyGame {
  FamilyGame(
    id: id, name: name, type: .other, description: "", createdBy: "a", members: [member("m1", "a"), member("m2", "b")],
    matches: matches, createdAt: t0, updatedAt: stamp)
}

private func match(_ id: String, stamp: Date? = t0) -> GameMatch {
  GameMatch(
    id: id, playedAt: t0,
    scores: [MatchScore(userId: "a", email: "a@x.com", points: 3), MatchScore(userId: "b", email: "b@x.com", points: 1)],
    updatedAt: stamp)
}

private func ledger(_ games: [FamilyGame]) -> LocalLedger {
  var l = LocalLedger(userId: "a")
  l.merge(serverGames: games, now: t0)
  return l
}

@Suite struct LocalLedgerTests {
  @Test func nothingIsPulledUntilTheFirstMerge() {
    #expect(LocalLedger(userId: "a").lastPulledAt == nil)
    #expect(ledger([]).lastPulledAt == t0)
  }

  @Test func aQueuedChangeShowsAtOnce() {
    var l = ledger([game()])
    var edited = game(name: "Renamed")
    edited.updatedAt = t0
    l.enqueue(LedgerAction(label: "update game", items: [LedgerItem(entity: .game, op: .upsert, id: "g", gameId: "g")]), games: [edited])
    #expect(l.liveGame("g")?.name == "Renamed")
    #expect(l.pendingCount == 1)
  }

  @Test func aDeleteHidesTheRowUntilTheServerConfirms() {
    var l = ledger([game(matches: [match("x")])])
    let action = LedgerBuilders.deleteMatch(gameId: "g", match: match("x"))
    l.enqueue(action)
    #expect(l.liveGame("g")?.matches.isEmpty == true)
    #expect(l.games["g"]?.matches.count == 1)
    l.markApplied(action.id)
    #expect(l.games["g"]?.matches.isEmpty == true)
    #expect(l.deleted.isEmpty)
  }

  @Test func deletingAGameHidesItWithItsChildren() {
    var l = ledger([game(matches: [match("x")])])
    l.enqueue(LedgerBuilders.deleteGame(game()))
    #expect(l.liveGames.isEmpty)
  }

  @Test func theServerStampBecomesTheVersionAndRebasesWhatWaits() {
    var l = ledger([game(matches: [match("x")])])
    let first = LedgerAction(label: "a", items: [LedgerItem(entity: .match, op: .upsert, id: "x", gameId: "g", base: t0)])
    let second = LedgerAction(label: "b", items: [LedgerItem(entity: .match, op: .upsert, id: "x", gameId: "g", base: t0)])
    l.enqueue(first)
    l.enqueue(second)
    l.markApplied(first.id, stamps: ["x": t1, "g": t1])
    #expect(l.games["g"]?.matches.first?.updatedAt == t1)
    #expect(l.games["g"]?.updatedAt == t1)
    #expect(l.outbox[0].items[0].base == t1)
  }

  @Test func aNewRowKeepsNoBaseWhenRebased() {
    var l = ledger([game()])
    let first = LedgerAction(label: "a", items: [LedgerItem(entity: .game, op: .upsert, id: "g", gameId: "g")])
    let second = LedgerAction(label: "b", items: [LedgerItem(entity: .game, op: .upsert, id: "g", gameId: "g", base: nil)])
    l.enqueue(first)
    l.enqueue(second)
    l.markApplied(first.id, stamps: ["g": t1])
    #expect(l.outbox[0].items[0].base == nil)
  }

  @Test func aPullKeepsWhatIsStillWaiting() {
    var l = ledger([game()])
    var mine = game(name: "Mine", matches: [match("new", stamp: nil)])
    mine.updatedAt = t0
    l.enqueue(
      LedgerAction(
        label: "x",
        items: [
          LedgerItem(entity: .game, op: .upsert, id: "g", gameId: "g"),
          LedgerItem(entity: .match, op: .upsert, id: "new", gameId: "g"),
        ]), games: [mine])
    l.merge(serverGames: [game(name: "Theirs", matches: [match("other")])], now: t1)
    let g = l.liveGame("g")
    #expect(g?.name == "Mine")
    #expect(Set(g?.matches.map(\.id) ?? []) == ["new", "other"])
  }

  @Test func aGameCreatedHereSurvivesAPullThatDoesNotHaveItYet() {
    var l = ledger([])
    let (action, g) = try! LedgerBuilders.createGame(
      id: "n", memberId: "m", userId: "a", email: "a@x.com", name: "New", type: .other, description: "", now: t0)
    l.enqueue(action, games: [g])
    l.merge(serverGames: [], now: t1)
    #expect(l.liveGame("n") != nil)
  }

  @Test func aRowThatIsGoneFromTheServerLeavesTheDevice() {
    var l = ledger([game(), game("other")])
    l.merge(serverGames: [game()], now: t1)
    #expect(l.liveGames.map(\.id) == ["g"])
  }

  @Test func keepMineSendsItAgainWithRestoreAndNoBase() {
    var l = ledger([game()])
    let action = LedgerAction(label: "x", items: [LedgerItem(entity: .game, op: .upsert, id: "g", gameId: "g", base: t0)])
    l.enqueue(action)
    l.markConflict(action.id, ids: ["g"], server: [])
    #expect(l.conflictCount == 1)
    #expect(l.readyActions.isEmpty)
    l.keepMine(action.id)
    #expect(l.readyActions.count == 1)
    #expect(l.outbox[0].items[0].restore == true)
    #expect(l.outbox[0].items[0].base == nil)
  }

  @Test func useTheOtherVersionRestoresTheServersMatch() {
    var l = ledger([game(matches: [match("x")])])
    var changed = match("x")
    changed.scores[0].points = 99
    var mine = game(matches: [changed])
    mine.updatedAt = t0
    let action = LedgerAction(label: "x", items: [LedgerItem(entity: .match, op: .upsert, id: "x", gameId: "g", base: t0)])
    l.enqueue(action, games: [mine])
    l.markConflict(action.id, ids: ["x"], server: [game(matches: [match("x", stamp: t1)])])
    l.useServer(action.id)
    #expect(l.liveGame("g")?.matches.first?.scores.first?.points == 3)
    #expect(l.outbox.isEmpty)
    #expect(l.serverGames.isEmpty)
  }

  @Test func useTheOtherVersionDropsAGameThatIsGoneThere() {
    var l = ledger([game()])
    let action = LedgerAction(label: "x", items: [LedgerItem(entity: .game, op: .upsert, id: "g", gameId: "g", base: t0)])
    l.enqueue(action)
    l.markConflict(action.id, ids: ["g"], server: [])
    #expect(l.serverGame("g") == nil)
    l.useServer(action.id)
    #expect(l.liveGames.isEmpty)
  }

  @Test func theLedgerSurvivesBeingSavedAsJSON() throws {
    var l = ledger([game(matches: [match("x")])])
    l.enqueue(LedgerBuilders.deleteMatch(gameId: "g", match: match("x")))
    let data = try JSONEncoder().encode(l)
    #expect(try JSONDecoder().decode(LocalLedger.self, from: data) == l)
  }
}
