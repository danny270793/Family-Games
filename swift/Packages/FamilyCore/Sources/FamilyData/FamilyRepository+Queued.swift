import FamilyCore
import Foundation

/// The queued path: each write becomes one action on the device ledger, which is shown at once
/// and sent to the server by `LedgerSync`. Used only while a device ledger is attached.
extension FamilyRepository {
  private func newId() -> String { UUID().uuidString.lowercased() }

  private func requireUser() throws -> String {
    guard let id = userId else { throw FamilyError.notSignedIn }
    return id
  }

  private func liveGame(_ id: String, _ sync: LedgerSync) async throws -> FamilyGame {
    guard let game = await sync.current.liveGame(id) else { throw GamesError("game_not_found") }
    return game
  }

  /// Queues [action] and shows [games] at once. It returns after the disk write; the upload runs in the
  /// background, so a slow connection never holds up the caller. The screens are told to reload when it ends.
  private func commit(_ action: LedgerAction, games: [FamilyGame] = [], sync: LedgerSync) async throws {
    try await sync.enqueue(action, games: games)
    sendInBackground(sync)
  }

  /// Sends what is queued without making the caller wait, then tells the app to reload from the device copy.
  func sendInBackground(_ sync: LedgerSync) {
    let queue = ledgerQueue
    sync.syncInBackground { await queue.notifyChange() }
  }

  func queuedCreateGame(name: String, type: GameType, description: String, sync: LedgerSync) async throws -> String {
    let uid = try requireUser()
    let id = newId()
    let built = try LedgerBuilders.createGame(
      id: id, memberId: newId(), userId: uid, email: email ?? "", name: name, type: type, description: description,
      now: .now)
    try await commit(built.action, games: [built.game], sync: sync)
    return id
  }

  func queuedUpdateGame(id: String, name: String, type: GameType, description: String, sync: LedgerSync) async throws {
    let previous = try await liveGame(id, sync)
    guard let built = try LedgerBuilders.updateGame(previous: previous, name: name, type: type, description: description)
    else { return }
    try await commit(built.action, games: [built.game], sync: sync)
  }

  func queuedDeleteGame(id: String, sync: LedgerSync) async throws {
    let game = try await liveGame(id, sync)
    try await commit(LedgerBuilders.deleteGame(game), sync: sync)
  }

  func queuedRemoveMember(id: String, sync: LedgerSync) async throws {
    guard let game = await sync.current.liveGames.first(where: { $0.members.contains { $0.id == id } }) else { return }
    try await commit(LedgerBuilders.removeMember(gameId: game.id, memberId: id), sync: sync)
  }

  func queuedSaveMatch(
    gameId: String, matchId: String?, playedAt: Date, scores: [ScoreDraft], sync: LedgerSync
  ) async throws -> String {
    let game = try await liveGame(gameId, sync)
    let built = try LedgerBuilders.saveMatch(
      game: game, matchId: matchId, newId: newId(), playedAt: playedAt, drafts: scores, now: .now)
    try await commit(built.action, games: [built.game], sync: sync)
    return built.action.items[0].id
  }

  func queuedDeleteMatch(id: String, sync: LedgerSync) async throws {
    guard let game = await sync.current.liveGames.first(where: { $0.matches.contains { $0.id == id } }),
      let match = game.matches.first(where: { $0.id == id })
    else { return }
    try await commit(LedgerBuilders.deleteMatch(gameId: game.id, match: match), sync: sync)
  }
}
