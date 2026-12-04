import FamilyCore
import Foundation
import Testing

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func game(_ type: GameType = .other) -> FamilyGame {
  FamilyGame(
    id: "g", name: "Catan", type: type, description: "", createdBy: "a",
    members: [GameMember(id: "m1", userId: "a", email: "a@x.com"), GameMember(id: "m2", userId: "b", email: "b@x.com")],
    matches: [], createdAt: now, updatedAt: now)
}

@Suite struct LedgerBuildersTests {
  @Test func creatingAGameIsOneActionWithTheGameAndItsOwner() throws {
    let (action, g) = try LedgerBuilders.createGame(
      id: "g", memberId: "m", userId: "a", email: "a@x.com", name: " Catan ", type: .other, description: "", now: now)
    #expect(action.items.map(\.entity) == [.game, .member])
    #expect(action.items.allSatisfy { $0.op == .upsert && $0.base == nil })
    #expect(g.name == "Catan")
    #expect(g.members.map(\.email) == ["a@x.com"])
  }

  @Test func aBlankNameIsRefusedBeforeItIsQueued() {
    #expect(throws: GamesError("name_required")) {
      try LedgerBuilders.createGame(
        id: "g", memberId: "m", userId: "a", email: "a@x.com", name: "  ", type: .other, description: "", now: now)
    }
  }

  @Test func anEditSendsOnlyTheChangedFieldsAndTheBase() throws {
    let built = try #require(try LedgerBuilders.updateGame(previous: game(), name: "Catan", type: .other, description: "fun"))
    #expect(built.action.items[0].fields == ["description"])
    #expect(built.action.items[0].base == now)
    #expect(built.game.description == "fun")
  }

  @Test func anEditThatChangesNothingBuildsNoAction() throws {
    #expect(try LedgerBuilders.updateGame(previous: game(), name: "Catan", type: .other, description: "") == nil)
  }

  @Test func sevenWondersScoresAreAddedUpLocally() throws {
    let drafts = [
      ScoreDraft(userId: "a", points: 0, maravilla: 10, monedas: 3, rojo: 7),
      ScoreDraft(userId: "b", points: 99, maravilla: 1),
    ]
    let scores = try LedgerBuilders.scores(for: game(.sevenWonders), drafts: drafts)
    #expect(scores.map(\.points) == [20, 1])
    #expect(scores.map(\.email) == ["a@x.com", "b@x.com"])
  }

  @Test func otherGamesKeepTheTypedTotalAndNoCategories() throws {
    let scores = try LedgerBuilders.scores(
      for: game(), drafts: [ScoreDraft(userId: "a", points: 5, maravilla: 9), ScoreDraft(userId: "b", points: 3)])
    #expect(scores.map(\.points) == [5, 3])
    #expect(scores[0].hasNoCategories)
  }

  @Test func theServerRulesAreCheckedLocally() {
    let g = game()
    #expect(throws: GamesError("at_least_two_players")) {
      try LedgerBuilders.scores(for: g, drafts: [ScoreDraft(userId: "a", points: 1)])
    }
    #expect(throws: GamesError("player_not_in_game")) {
      try LedgerBuilders.scores(for: g, drafts: [ScoreDraft(userId: "a", points: 1), ScoreDraft(userId: "z", points: 1)])
    }
    #expect(throws: GamesError("duplicate_player")) {
      try LedgerBuilders.scores(for: g, drafts: [ScoreDraft(userId: "a", points: 1), ScoreDraft(userId: "a", points: 2)])
    }
  }

  @Test func savingANewMatchAddsItToTheGameNewestFirst() throws {
    let drafts = [ScoreDraft(userId: "a", points: 5), ScoreDraft(userId: "b", points: 3)]
    let first = try LedgerBuilders.saveMatch(game: game(), matchId: nil, newId: "x", playedAt: now, drafts: drafts, now: now)
    let second = try LedgerBuilders.saveMatch(
      game: first.game, matchId: nil, newId: "y", playedAt: now.addingTimeInterval(60), drafts: drafts, now: now)
    #expect(second.game.matches.map(\.id) == ["y", "x"])
    #expect(first.action.items[0].fields == nil)
    #expect(first.action.items[0].base == nil)
  }

  @Test func editingAMatchNamesTheFieldsThatChanged() throws {
    let drafts = [ScoreDraft(userId: "a", points: 5), ScoreDraft(userId: "b", points: 3)]
    var g = try LedgerBuilders.saveMatch(game: game(), matchId: nil, newId: "x", playedAt: now, drafts: drafts, now: now).game
    g.matches[0].updatedAt = now
    let sameScoresNewTime = try LedgerBuilders.saveMatch(
      game: g, matchId: "x", newId: "-", playedAt: now.addingTimeInterval(3600), drafts: drafts, now: now)
    #expect(sameScoresNewTime.action.items[0].fields == ["played_at"])
    #expect(sameScoresNewTime.action.items[0].base == now)
    let newScores = try LedgerBuilders.saveMatch(
      game: g, matchId: "x", newId: "-", playedAt: now,
      drafts: [ScoreDraft(userId: "a", points: 1), ScoreDraft(userId: "b", points: 3)], now: now)
    #expect(newScores.action.items[0].fields == ["scores"])
  }

  @Test func editingAMissingMatchIsRefused() {
    #expect(throws: GamesError("match_not_found")) {
      try LedgerBuilders.saveMatch(
        game: game(), matchId: "nope", newId: "-", playedAt: now,
        drafts: [ScoreDraft(userId: "a", points: 1), ScoreDraft(userId: "b", points: 1)], now: now)
    }
  }

  @Test func theMatchRowCarriesTheScoresAsAnArray() throws {
    let drafts = [ScoreDraft(userId: "a", points: 5), ScoreDraft(userId: "b", points: 3)]
    let built = try LedgerBuilders.saveMatch(game: game(), matchId: nil, newId: "x", playedAt: now, drafts: drafts, now: now)
    guard case .array(let rows) = built.action.items[0].row?["scores"] else { Issue.record("no scores"); return }
    #expect(rows.count == 2)
    let data = try JSONEncoder().encode(built.action)
    #expect(try JSONDecoder().decode(LedgerAction.self, from: data) == built.action)
  }
}
