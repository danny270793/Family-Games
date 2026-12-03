import Foundation

/// The games as the device sees them: the rows it knows plus the actions not yet sent.
/// Screens read this, so they show a change the moment it is made, online or not.
/// Pure value type: no network, no disk.
public struct LocalLedger: Codable, Sendable, Equatable {
  public var userId: String?
  /// When the server's copy was last downloaded. Nil until the first successful pull:
  /// until then the device copy is empty and must not stand in for the server.
  public private(set) var lastPulledAt: Date?
  /// Every game with its members, matches and scores.
  public private(set) var games: [String: FamilyGame] = [:]
  /// Ids (games, matches, members) deleted on this device; the row stays until the server confirms.
  public private(set) var deleted: Set<String> = []
  /// The server's copy of the games touched by a refused action, so the user can compare.
  /// A game missing from it no longer exists there.
  public private(set) var serverGames: [String: FamilyGame] = [:]
  /// Actions waiting for the server, oldest first.
  public private(set) var outbox: [LedgerAction] = []

  public init(userId: String? = nil) { self.userId = userId }

  // MARK: Reading

  /// What the user sees: everything not deleted, newest game first (as the server query orders).
  public var liveGames: [FamilyGame] {
    games.values
      .filter { !deleted.contains($0.id) }
      .map(live)
      .sorted {
        let a = $0.createdAt ?? .distantFuture
        let b = $1.createdAt ?? .distantFuture
        return a != b ? a > b : $0.id > $1.id
      }
  }

  public func liveGame(_ id: String) -> FamilyGame? {
    guard !deleted.contains(id), let game = games[id] else { return nil }
    return live(game)
  }

  private func live(_ game: FamilyGame) -> FamilyGame {
    var g = game
    g.members.removeAll { deleted.contains($0.id) }
    g.matches.removeAll { deleted.contains($0.id) }
    return g
  }

  public var pendingCount: Int { outbox.filter { $0.status == .pending }.count }
  public var conflictCount: Int { outbox.filter { $0.status == .conflict }.count }

  /// Actions the engine may send now. A conflict waits for the user.
  public var readyActions: [LedgerAction] { outbox.filter { $0.status == .pending } }

  public func hasPendingChange(for id: String) -> Bool {
    outbox.contains { action in action.items.contains { $0.id == id } }
  }

  // MARK: Writing (applied here first, sent later)

  /// Applies [action] to what the screens see and queues it for the server.
  /// [games] are the new snapshots of the games the action writes.
  public mutating func enqueue(_ action: LedgerAction, games snapshots: [FamilyGame] = []) {
    for game in snapshots {
      games[game.id] = game
      deleted.remove(game.id)
    }
    for item in action.items where item.op == .delete { deleted.insert(item.id) }
    outbox.append(action)
  }

  // MARK: What the server answered

  /// The server wrote the action. Rows deleted by it can go. [stamps] are the updatedAt the
  /// server gave each written row: the device adopts them as the row's version, and any change
  /// still waiting on that row is re-based on them, so it is not read as "changed elsewhere".
  public mutating func markApplied(_ actionId: UUID, stamps: [String: Date] = [:]) {
    guard let action = outbox.first(where: { $0.id == actionId }) else { return }
    for item in action.items where item.op == .delete { remove(item) }
    outbox.removeAll { $0.id == actionId }
    for (id, stamp) in stamps {
      for key in games.keys {
        if key == id { games[key]?.updatedAt = stamp }
        if let m = games[key]?.matches.firstIndex(where: { $0.id == id }) { games[key]?.matches[m].updatedAt = stamp }
      }
      for i in outbox.indices {
        for j in outbox[i].items.indices where outbox[i].items[j].id == id && outbox[i].items[j].base != nil {
          outbox[i].items[j].base = stamp
        }
      }
    }
  }

  /// Physically removes a row the server confirmed deleted.
  private mutating func remove(_ item: LedgerItem) {
    deleted.remove(item.id)
    switch item.entity {
    case .game: games[item.id] = nil
    case .match: for key in games.keys { games[key]?.matches.removeAll { $0.id == item.id } }
    case .member: for key in games.keys { games[key]?.members.removeAll { $0.id == item.id } }
    }
  }

  /// The server refused the action because these rows changed there. Nothing was written.
  /// [server] are the server's current copies of the games involved (a game missing from it is gone).
  public mutating func markConflict(_ actionId: UUID, ids: [String], server: [FamilyGame] = []) {
    guard let i = outbox.firstIndex(where: { $0.id == actionId }) else { return }
    outbox[i].status = .conflict
    outbox[i].conflictIds = ids
    for item in outbox[i].items {
      guard let gid = item.gameId else { continue }
      serverGames[gid] = server.first { $0.id == gid }
    }
  }

  /// The server's copy of [gameId], nil when the server no longer has it.
  public func serverGame(_ gameId: String) -> FamilyGame? { serverGames[gameId] }

  /// "Use the other version": show and keep the server's copy of the rows, and drop this change.
  public mutating func useServer(_ actionId: UUID) {
    guard let action = outbox.first(where: { $0.id == actionId }) else { return }
    for item in action.items {
      deleted.remove(item.id)
      let gid = item.gameId ?? item.id
      let theirs = serverGames[gid]
      switch item.entity {
      case .game:
        if var server = theirs {
          // The game's own fields come from the server; rows under it stay as they are.
          if let mine = games[gid] {
            server.members = mine.members
            server.matches = mine.matches
          }
          games[gid] = server
        } else {
          games[gid] = nil
        }
      case .match:
        guard games[gid] != nil else { continue }
        games[gid]?.matches.removeAll { $0.id == item.id }
        if let match = theirs?.matches.first(where: { $0.id == item.id }) { games[gid]?.matches.append(match) }
        if theirs == nil { games[gid] = nil }
      case .member:
        guard games[gid] != nil else { continue }
        games[gid]?.members.removeAll { $0.id == item.id }
        if let member = theirs?.members.first(where: { $0.id == item.id }) { games[gid]?.members.append(member) }
        if theirs == nil { games[gid] = nil }
      }
      if let g = games[gid] { games[gid] = g.sortedChildren() }
    }
    outbox.removeAll { $0.id == actionId }
    dropUnusedServerCopies()
  }

  /// "Keep mine": send the action again, restoring rows deleted elsewhere.
  public mutating func keepMine(_ actionId: UUID) {
    guard let i = outbox.firstIndex(where: { $0.id == actionId }) else { return }
    for j in outbox[i].items.indices {
      outbox[i].items[j].base = nil
      outbox[i].items[j].restore = true
    }
    outbox[i].status = .pending
    outbox[i].conflictIds = []
  }

  private mutating func dropUnusedServerCopies() {
    let used = Set(outbox.filter { $0.status == .conflict }.flatMap { $0.items.compactMap(\.gameId) })
    serverGames = serverGames.filter { used.contains($0.key) }
  }

  // MARK: Pulling

  /// Replaces the known rows with the server's, keeping what the user changed and has not sent yet.
  public mutating func merge(serverGames server: [FamilyGame], now: Date = .now) {
    lastPulledAt = now
    let pending = Set(outbox.flatMap { $0.items.map(\.id) })
    var merged: [String: FamilyGame] = [:]
    for theirs in server {
      var game = theirs
      if let mine = games[theirs.id] {
        if pending.contains(theirs.id) {
          game.name = mine.name
          game.type = mine.type
          game.description = mine.description
          game.updatedAt = mine.updatedAt
        }
        for member in mine.members where pending.contains(member.id) && !game.members.contains(where: { $0.id == member.id }) {
          game.members.append(member)
        }
        for match in mine.matches where pending.contains(match.id) {
          if let i = game.matches.firstIndex(where: { $0.id == match.id }) {
            game.matches[i] = match
          } else {
            game.matches.append(match)
          }
        }
      }
      merged[game.id] = game.sortedChildren()
    }
    // Games created here that the server has not seen yet.
    for id in pending where merged[id] == nil { if let mine = games[id] { merged[id] = mine } }
    games = merged
    // Ids deleted here that the server no longer has need no hiding any more.
    let known = Set(merged.values.flatMap { [$0.id] + $0.members.map(\.id) + $0.matches.map(\.id) })
    deleted = deleted.filter { known.contains($0) || pending.contains($0) }
  }
}
