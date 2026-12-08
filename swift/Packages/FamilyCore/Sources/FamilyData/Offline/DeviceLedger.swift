import FamilyCore
import Foundation

/// The device copy for one signed-in user. It starts once, sends what is waiting, and puts the
/// copy in front of the repository. A copy that was downloaded in an earlier run goes in front
/// right at `start`, with no network involved; only the very first run (nothing downloaded yet)
/// keeps reading the server until `syncNow` has filled the copy, so it never shows an empty app.
public actor DeviceLedger {
  private let currentUserId: @Sendable () -> String?
  private let queue: LedgerQueue
  private let remote: LedgerRemote
  private let store: LedgerStore
  private var sync: LedgerSync?
  private var userId: String?
  private var attached = false
  private var starting: Task<Void, Never>?

  public init(
    userId: @escaping @Sendable () -> String?, queue: LedgerQueue, remote: LedgerRemote,
    store: LedgerStore = .shared
  ) {
    self.currentUserId = userId
    self.queue = queue
    self.remote = remote
    self.store = store
  }

  public init(repo: FamilyRepository, store: LedgerStore = .shared) {
    self.init(userId: { [unowned repo] in repo.userId }, queue: repo.ledgerQueue, remote: repo, store: store)
  }

  /// Opens the copy for the signed-in user. Calling it again (also at the same time) does nothing
  /// more: every caller returns once the copy is open.
  public func start() async {
    if let starting { return await starting.value }
    guard sync == nil, let uid = currentUserId() else { return }
    let task = Task { await self.open(uid) }
    starting = task
    await task.value
  }

  private func open(_ uid: String) async {
    let s = LedgerSync(userId: uid, store: store, remote: remote)
    await s.open()
    sync = s
    userId = uid
    if !attached, await s.current.lastPulledAt != nil {
      await queue.attach(s)
      attached = true
    }
  }

  /// Sends what is waiting and brings the server's changes in.
  @discardableResult
  public func syncNow() async -> SyncResult? {
    await start()
    guard let sync else { return nil }
    let result = await sync.sync()
    if !attached, await sync.current.lastPulledAt != nil {
      await queue.attach(sync)
      attached = true
    }
    return result
  }

  /// What the device holds right now, or nil before `start`.
  public func snapshot() async -> LocalLedger? { await sync?.current }

  /// "Keep mine" on a conflicted change.
  public func keepMine(_ id: UUID) async { try? await sync?.keepMine(id) }

  /// "Use the other version" on a conflicted change.
  public func useServer(_ id: UUID) async { try? await sync?.useServer(id) }

  /// Sign-out: detaches the copy and erases this user's files, unsent changes included.
  public func stop() async {
    await queue.attach(nil)
    starting?.cancel()
    if let userId { try? await store.erase(userId: userId) }
    sync = nil
    userId = nil
    attached = false
    starting = nil
  }
}
