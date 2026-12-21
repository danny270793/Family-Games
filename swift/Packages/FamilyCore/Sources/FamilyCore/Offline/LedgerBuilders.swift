import Foundation

/// Builds the actions the repository queues, and the game as it looks once the action is applied.
/// Pure functions: no network, no disk. They check what the server checks, so an action that
/// reaches the queue is one the server accepts.
public enum LedgerBuilders {
  // MARK: Rows

  public static func gameRow(name: String, type: GameType, description: String) -> [String: JSONValue] {
    ["name": .string(name), "type": .string(type.rawValue), "description": .string(description)]
  }

  public static func scoreRow(_ s: MatchScore) -> JSONValue {
    .object([
      "user_id": .string(s.userId), "points": .number(Double(s.points)),
      "maravilla": .number(Double(s.maravilla)), "monedas": .number(Double(s.monedas)),
      "rojo": .number(Double(s.rojo)), "azul": .number(Double(s.azul)),
      "amarillo": .number(Double(s.amarillo)), "verde": .number(Double(s.verde)),
      "morado": .number(Double(s.morado)),
    ])
  }

  public static func matchRow(gameId: String, playedAt: Date, scores: [MatchScore]) -> [String: JSONValue] {
    [
      "game_id": .string(gameId), "played_at": .string(formatWallClock(playedAt)),
      "scores": .array(scores.map(scoreRow)),
    ]
  }

  // MARK: Games

  /// A new game and its owner as the first member (what `fg_create_game` does).
  public static func createGame(
    id: String, memberId: String, userId: String, email: String, name: String, type: GameType,
    description: String, now: Date
  ) throws -> (action: LedgerAction, game: FamilyGame) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let description = description.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw GamesError("name_required") }
    let game = FamilyGame(
      id: id, name: name, type: type, description: description, createdBy: userId,
      members: [GameMember(id: memberId, userId: userId, email: email)], matches: [], createdAt: now, updatedAt: nil)
    let items = [
      LedgerItem(
        entity: .game, op: .upsert, id: id, gameId: id, row: gameRow(name: name, type: type, description: description)),
      LedgerItem(
        entity: .member, op: .upsert, id: memberId, gameId: id,
        row: ["game_id": .string(id), "user_id": .string(userId)]),
    ]
    return (LedgerAction(label: "create game", items: items), game)
  }

  /// The columns that differ, named as in `fg_games`.
  public static func changedFields(from old: FamilyGame, name: String, type: GameType, description: String) -> [String] {
    var out: [String] = []
    if old.name != name { out.append("name") }
    if old.type != type { out.append("type") }
    if old.description != description { out.append("description") }
    return out
  }

  /// An edit of the game's own fields. Nil when nothing changed.
  public static func updateGame(previous: FamilyGame, name: String, type: GameType, description: String) throws
    -> (action: LedgerAction, game: FamilyGame)?
  {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let description = description.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw GamesError("name_required") }
    let fields = changedFields(from: previous, name: name, type: type, description: description)
    guard !fields.isEmpty else { return nil }
    var game = previous
    game.name = name
    game.type = type
    game.description = description
    let item = LedgerItem(
      entity: .game, op: .upsert, id: previous.id, gameId: previous.id, base: previous.updatedAt,
      row: gameRow(name: name, type: type, description: description), fields: fields)
    return (LedgerAction(label: "update game", items: [item]), game)
  }

  public static func deleteGame(_ game: FamilyGame) -> LedgerAction {
    LedgerAction(
      label: "delete game",
      items: [LedgerItem(entity: .game, op: .delete, id: game.id, gameId: game.id, base: game.updatedAt)])
  }

  public static func removeMember(gameId: String, memberId: String) -> LedgerAction {
    LedgerAction(
      label: "remove member",
      items: [LedgerItem(entity: .member, op: .delete, id: memberId, gameId: gameId)])
  }

  // MARK: Matches

  /// The scores of a match as stored: seven wonders adds its categories up, any other game keeps
  /// the total typed and zero categories; the email comes from the game's members. This is what
  /// `fg_save_match` computes on the server.
  public static func scores(for game: FamilyGame, drafts: [ScoreDraft]) throws -> [MatchScore] {
    guard drafts.count >= 2 else { throw GamesError("at_least_two_players") }
    var seen = Set<String>()
    return try drafts.map { d in
      guard seen.insert(d.userId).inserted else { throw GamesError("duplicate_player") }
      guard let member = game.members.first(where: { $0.userId == d.userId }) else {
        throw GamesError("player_not_in_game")
      }
      if game.type == .sevenWonders {
        return MatchScore(
          userId: d.userId, email: member.email,
          points: sevenWondersTotal(
            maravilla: d.maravilla, monedas: d.monedas, rojo: d.rojo, azul: d.azul, amarillo: d.amarillo,
            verde: d.verde, morado: d.morado, leaders: d.leaders, cities: d.cities),
          maravilla: d.maravilla, monedas: d.monedas, rojo: d.rojo, azul: d.azul, amarillo: d.amarillo,
          verde: d.verde, morado: d.morado, leaders: d.leaders, cities: d.cities)
      }
      return MatchScore(userId: d.userId, email: member.email, points: d.points)
    }
  }

  /// Inserts ([matchId] nil) or edits a match. An edit only sends what changed (the time, the scores).
  public static func saveMatch(
    game: FamilyGame, matchId: String?, newId: String, playedAt: Date, drafts: [ScoreDraft], now: Date
  ) throws -> (action: LedgerAction, game: FamilyGame) {
    let scores = try scores(for: game, drafts: drafts)
    let previous = matchId.flatMap { id in game.matches.first { $0.id == id } }
    if matchId != nil && previous == nil { throw GamesError("match_not_found") }
    let id = previous?.id ?? newId
    let match = GameMatch(id: id, playedAt: playedAt, scores: scores, updatedAt: previous?.updatedAt)
    var fields: [String]?
    if let previous {
      var changed: [String] = []
      if formatWallClock(previous.playedAt) != formatWallClock(playedAt) { changed.append("played_at") }
      if !sameScores(previous.scores, scores) { changed.append("scores") }
      fields = changed
    }
    let item = LedgerItem(
      entity: .match, op: .upsert, id: id, gameId: game.id, base: previous?.updatedAt,
      row: matchRow(gameId: game.id, playedAt: playedAt, scores: scores), fields: fields)
    var next = game
    if let i = next.matches.firstIndex(where: { $0.id == id }) { next.matches[i] = match } else { next.matches.append(match) }
    return (LedgerAction(label: "save match", items: [item]), next.sortedChildren())
  }

  private static func sameScores(_ a: [MatchScore], _ b: [MatchScore]) -> Bool {
    a.sorted { $0.userId < $1.userId } == b.sorted { $0.userId < $1.userId }
  }

  public static func deleteMatch(gameId: String, match: GameMatch) -> LedgerAction {
    LedgerAction(
      label: "delete match",
      items: [LedgerItem(entity: .match, op: .delete, id: match.id, gameId: gameId, base: match.updatedAt)])
  }
}
