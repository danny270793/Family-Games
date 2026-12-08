import FamilyCore
import Foundation

/// What the server answers for one action.
public enum ApplyOutcome: Equatable, Sendable {
  /// Written now. [stamps] is the `updated_at` the server gave each row it wrote (row id to time).
  case applied(stamps: [String: Date])
  /// Written before (same action id): nothing to do.
  case duplicate
  /// Refused because these rows changed on the server (or the server rejects the action for good).
  /// Nothing was written.
  case conflict(ids: [String])
}

/// The server side of the sync. `FamilyRepository` implements it over Supabase; tests use a fake.
public protocol LedgerRemote: Sendable {
  /// Every game the signed-in user can see, with members, matches and scores.
  func pullLedger() async throws -> [FamilyGame]
  /// Sends one action (`fg_apply_action`).
  func apply(_ action: LedgerAction) async throws -> ApplyOutcome
}

/// How a sync run ended.
public enum SyncResult: Equatable, Sendable {
  /// Everything queued was sent.
  case synced
  /// No connection: the queue stays on the device.
  case offline
  /// Stopped at a conflict: the user has to decide before later actions go out.
  case needsAttention(conflicts: Int)
  /// Something else went wrong; the queue stays and the next run retries.
  case failed(String)
}

/// Keeps `LocalLedger` and the server in step: pull, then send the queue in order.
/// Every change is saved to disk before the next step, so a crash loses nothing.
public actor LedgerSync {
  private let store: LedgerStore
  private let remote: LedgerRemote
  private let userId: String
  private var ledger: LocalLedger
  private var running = false
  /// Another call came in while a pass was running.
  private var rerun = false

  public init(userId: String, store: LedgerStore, remote: LedgerRemote) {
    self.userId = userId
    self.store = store
    self.remote = remote
    self.ledger = LocalLedger(userId: userId)
  }

  /// Loads what is on disk. Call once at start-up, before any read or sync.
  public func open() async {
    ledger = await store.load(userId: userId)
  }

  /// What the screens show.
  public var current: LocalLedger { ledger }

  /// Queues [action] and shows [games] at once. Returns after the disk write.
  public func enqueue(_ action: LedgerAction, games: [FamilyGame] = []) async throws {
    ledger.enqueue(action, games: games)
    try await store.save(ledger)
  }

  /// "Keep mine" on a conflicted action.
  public func keepMine(_ actionId: UUID) async throws {
    ledger.keepMine(actionId)
    try await store.save(ledger)
  }

  /// "Use the other version" on a conflicted action: keeps the server's copy and drops mine.
  public func useServer(_ actionId: UUID) async throws {
    ledger.useServer(actionId)
    try await store.save(ledger)
  }

  /// Pulls the server copy, then sends the queue oldest first. A second call while one is running returns
  /// `.synced` at once instead of running twice, but it is not lost: the running one does one more pass for
  /// whatever was queued meanwhile, so a change made during an upload is still sent.
  public func sync() async -> SyncResult {
    if running {
      rerun = true
      return .synced
    }
    running = true
    defer { running = false }
    var result = await pass()
    while rerun, case .synced = result {
      rerun = false
      result = await pass()
    }
    rerun = false
    return result
  }

  /// Starts `sync()` without making the caller wait, and calls [finished] when it ends. A change is
  /// already on the device and on screen once `enqueue` returns, so a slow or missing connection only
  /// delays the upload.
  public nonisolated func syncInBackground(then finished: (@Sendable () async -> Void)? = nil) {
    Task.detached { [self] in
      _ = await sync()
      await finished?()
    }
  }

  /// One run: pull, then send the queue.
  private func pass() async -> SyncResult {
    do {
      let server = try await remote.pullLedger()
      ledger.merge(serverGames: server)
      try await store.save(ledger)
    } catch {
      return Self.result(for: error)
    }

    // Read each action from the queue right before sending it: an earlier action that was
    // just applied may have re-based this one on the server's stamp.
    for id in ledger.readyActions.map(\.id) {
      guard let action = ledger.outbox.first(where: { $0.id == id }), action.status == .pending else { continue }
      do {
        switch try await remote.apply(action) {
        case .applied(let stamps):
          ledger.markApplied(action.id, stamps: stamps)
        case .duplicate:
          ledger.markApplied(action.id)
        case .conflict(let ids):
          // Download the server's copies so the user can compare the two versions.
          let server = (try? await remote.pullLedger()) ?? []
          ledger.markConflict(action.id, ids: ids, server: server)
          try await store.save(ledger)
          return .needsAttention(conflicts: ledger.conflictCount)
        }
        try await store.save(ledger)
      } catch {
        return Self.result(for: error)
      }
    }
    return ledger.conflictCount > 0 ? .needsAttention(conflicts: ledger.conflictCount) : .synced
  }

  private static func result(for error: Error) -> SyncResult {
    if let e = error as? URLError, e.code != .cancelled { return .offline }
    return .failed(error.localizedDescription)
  }
}
