import FamilyCore
import FamilyData
import SwiftUI

/// Signed-in data. Games come with their members, matches and scores in one query,
/// so every screen reads from `games` and a write just reloads it.
@MainActor @Observable
final class AppModel {
  private(set) var repo: FamilyRepository?
  private(set) var isSignedIn = false
  private(set) var games: [FamilyGame] = []
  private(set) var loading = false
  private(set) var loaded = false
  /// A copy of this user's data is saved on the device, so the screens fill in at once and never need a loader.
  private(set) var hasSavedCopy = false
  /// Only the very first run, with nothing saved yet, waits behind a loader.
  var showsLoader: Bool { loading && !loaded && !hasSavedCopy }
  var loadError: String?
  var actionError: String?
  /// Changes saved on this device and not sent yet.
  private(set) var ledgerPending = 0
  /// Changes the server refused because the same record changed elsewhere; the user decides.
  private(set) var ledgerConflicts: [LedgerAction] = []
  private(set) var isOnline = true
  /// Bumped whenever the device copy changes, so the sync screen reloads.
  private(set) var ledgerVersion = 0
  /// The device copy for the signed-in user (nil without a session or without a server config).
  private var deviceLedger: DeviceLedger?
  private var networkTask: Task<Void, Never>?

  /// Changes that would be lost if the user signed out now.
  var unsentCount: Int { ledgerPending + ledgerConflicts.count }

  init() {
    repo = FamilyConfig.fromBundle().map { FamilyRepository(config: $0) }
    isSignedIn = repo?.hasSession ?? false
    if let repo {
      Task { await observeAuth(repo) }
    }
    if isSignedIn { attachLedger() }
  }

  /// Opens the device copy for the signed-in user and keeps it in step with the network.
  /// A copy saved by an earlier run is shown at once with no network; the first sync of the run
  /// then runs in the background. Only the very first run reads the server before showing data.
  func attachLedger() {
    guard let repo, let uid = repo.userId, deviceLedger == nil else { return }
    hasSavedCopy = LedgerStore.shared.hasSavedCopy(userId: uid)
    let device = DeviceLedger(repo: repo)
    deviceLedger = device
    Task {
      await repo.ledgerQueue.setOnChange { [weak self] in
        Task { @MainActor in await self?.backgroundWorkEnded() }
      }
      await device.start()
      await refreshLedgerStatus()
      // Saved data first, from the device, with no network; the very first run has none, so its
      // sync (which reloads when done) is the first read.
      if hasSavedCopy { await reload() }
      await syncNow()
    }
    networkTask?.cancel()
    networkTask = Task {
      for await online in NetworkMonitor().updates {
        isOnline = online
        if online { await syncNow() }
      }
    }
  }

  /// An upload or download ended in the background: show what the device copy holds now.
  private func backgroundWorkEnded() async {
    await refreshLedgerStatus()
    await reload()
  }

  /// Sends what is waiting and brings the server's changes in.
  func syncNow() async {
    await deviceLedger?.syncNow()
    await refreshLedgerStatus()
    await reload()
  }

  /// Pull to refresh: sync when there is a device copy, otherwise just reload.
  func refresh() async {
    if deviceLedger != nil { await syncNow() } else { await reload() }
  }

  /// Counts what is pending and what needs a decision, from the device copy.
  func refreshLedgerStatus() async {
    guard let ledger = await deviceLedger?.snapshot() else {
      ledgerPending = 0
      ledgerConflicts = []
      return
    }
    ledgerPending = ledger.pendingCount
    ledgerConflicts = ledger.outbox.filter { $0.status == .conflict }
    ledgerVersion += 1
  }

  /// The device copy, for the sync screen.
  func currentLedger() async -> LocalLedger? { await deviceLedger?.snapshot() }

  /// "Keep mine": send the conflicted change again so it replaces the other version.
  func keepMine(_ id: UUID) async {
    await deviceLedger?.keepMine(id)
    await syncNow()
  }

  /// "Use the other version": keep the server's copy and drop my change.
  func useServer(_ id: UUID) async {
    await deviceLedger?.useServer(id)
    await refreshLedgerStatus()
    await reload()
  }

  private func observeAuth(_ repo: FamilyRepository) async {
    for await (_, session) in repo.client.auth.authStateChanges {
      let signedIn = session != nil
      if signedIn != isSignedIn {
        isSignedIn = signedIn
        if signedIn { attachLedger() } else { await detachLedger(); clear() }
      }
    }
  }

  var userId: String? { repo?.userId }

  func game(_ id: String) -> FamilyGame? { games.first { $0.id == id } }

  func loadIfNeeded() async {
    guard isSignedIn, !loaded, !loading else { return }
    await reload()
  }

  func reload() async {
    guard let repo, isSignedIn else { return }
    // Open the device copy first, so this read never goes to the network while a saved copy exists.
    await deviceLedger?.start()
    loading = true
    defer { loading = false }
    do {
      let latest = try await repo.games()
      if latest != games { games = latest }
      loadError = nil
      loaded = true
    } catch {
      FamilyLog.error("load failed", error)
      if !loaded { loadError = L("unexpectedError") }
    }
  }

  func signIn(email: String, password: String) async throws {
    guard let repo else { throw FamilyError.notConfigured }
    try await repo.signIn(email: email, password: password)
    isSignedIn = true
    loaded = false
    attachLedger()
    await reload()
  }

  /// Sign-out erases this user's device copy, including changes not yet sent. The sign-out
  /// screen warns about them first (`unsentCount`).
  func signOut() async {
    await detachLedger()
    try? await repo?.signOut()
    isSignedIn = false
    clear()
  }

  private func detachLedger() async {
    networkTask?.cancel()
    networkTask = nil
    await repo?.ledgerQueue.setOnChange(nil)
    await deviceLedger?.stop()
    deviceLedger = nil
    ledgerPending = 0
    ledgerConflicts = []
  }

  private func clear() {
    games = []
    hasSavedCopy = false
    loaded = false
    loadError = nil
  }

  // MARK: Actions. Each returns nil on success or an error code (see `gamesMessage`).

  /// Returns the new game's id, or an error code.
  func createGame(name: String, type: GameType, description: String) async -> Result<String, GamesError> {
    await attempt("create game") { try await $0.createGame(name: name, type: type, description: description) }
  }

  func updateGame(id: String, name: String, type: GameType, description: String) async -> String? {
    await run("update game") { try await $0.updateGame(id: id, name: name, type: type, description: description) }
  }

  func deleteGame(id: String) async -> String? {
    await run("delete game") { try await $0.deleteGame(id: id) }
  }

  func addMember(gameId: String, email: String) async -> String? {
    await run("add member") { try await $0.addMember(gameId: gameId, email: email) }
  }

  func removeMember(id: String) async -> String? {
    await run("remove member") { try await $0.removeMember(id: id) }
  }

  func saveMatch(gameId: String, matchId: String?, playedAt: Date, scores: [ScoreDraft]) async -> String? {
    await run("save match") {
      try await $0.saveMatch(gameId: gameId, matchId: matchId, playedAt: playedAt, scores: scores)
    }
  }

  func deleteMatch(id: String) async -> String? {
    await run("delete match") { try await $0.deleteMatch(id: id) }
  }

  private func run<T>(_ label: String, _ work: (FamilyRepository) async throws -> T) async -> String? {
    switch await attempt(label, work) {
    case .success: nil
    case .failure(let error): error.code
    }
  }

  private func attempt<T>(_ label: String, _ work: (FamilyRepository) async throws -> T) async -> Result<T, GamesError> {
    guard let repo else { return .failure(GamesError("unexpected")) }
    do {
      let value = try await work(repo)
      await refreshLedgerStatus()
      await reload()
      return .success(value)
    } catch let error as GamesError {
      FamilyLog.error("\(label) failed: \(error.code)")
      return .failure(error)
    } catch {
      FamilyLog.error("\(label) failed", error)
      return .failure(GamesError("unexpected"))
    }
  }
}

func gamesMessage(_ code: String) -> String {
  switch code {
  case "user_not_found": L("playerNotFound")
  case "already_member": L("playerAlreadyAdded")
  case "at_least_two_players": L("atLeastTwoPlayers")
  case "name_required": L("fieldRequired")
  case "offline": L("addPlayerNeedsConnection")
  default: L("unexpectedError")
  }
}
