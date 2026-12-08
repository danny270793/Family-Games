import FamilyCore
import Foundation
import Testing

@testable import FamilyData

private let when = Date(timeIntervalSince1970: 1_800_000_000)

private func root() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent("family-local-first-\(UUID().uuidString)", isDirectory: true)
}

private func game(_ id: String, name: String = "G") -> FamilyGame {
  FamilyGame(
    id: id, name: name, type: .other, description: "", createdBy: "u",
    members: [GameMember(id: "m-\(id)", userId: "u", email: "u@x.com")], matches: [], createdAt: when, updatedAt: when)
}

private func rename(_ id: String, to name: String) -> (LedgerAction, FamilyGame) {
  let item = LedgerItem(
    entity: .game, op: .upsert, id: id, gameId: id, base: when,
    row: LedgerBuilders.gameRow(name: name, type: .other, description: ""), fields: ["name"])
  return (LedgerAction(label: name, items: [item]), game(id, name: name))
}

/// A server that never answers: every call waits until the task is cancelled.
private struct SilentRemote: LedgerRemote {
  func pullLedger() async throws -> [FamilyGame] {
    try await Task.sleep(for: .seconds(3600))
    return []
  }

  func apply(_ action: LedgerAction) async throws -> ApplyOutcome {
    try await Task.sleep(for: .seconds(3600))
    return .duplicate
  }
}

/// A server that answers from a script, and counts the downloads.
private actor CountingRemote: LedgerRemote {
  private(set) var pulls = 0
  private(set) var sent: [UUID] = []
  var gate: CheckedContinuation<Void, Never>?
  var holdFirstApply = false

  func holdNextApply() { holdFirstApply = true }
  func release() { gate?.resume(); gate = nil }

  func pullLedger() async throws -> [FamilyGame] {
    pulls += 1
    return [game("g")]
  }

  func apply(_ action: LedgerAction) async throws -> ApplyOutcome {
    sent.append(action.id)
    if holdFirstApply {
      holdFirstApply = false
      await withCheckedContinuation { gate = $0 }
    }
    return .applied(stamps: [:])
  }
}

private func fakeRepo() -> FamilyRepository {
  FamilyRepository(config: FamilyConfig(url: URL(string: "https://unreachable.invalid")!, anonKey: "k"))
}

/// Saves a ledger that was downloaded in an earlier run.
private func saveDownloaded(_ dir: URL, games: [FamilyGame]) async throws -> LedgerStore {
  let store = LedgerStore(root: dir)
  var ledger = LocalLedger(userId: "u")
  ledger.merge(serverGames: games)
  try await store.save(ledger)
  return store
}

@Suite struct LocalFirstTests {
  @Test func aSavedCopyIsAttachedAtStartAndReadsNeverTouchTheServer() async throws {
    let store = try await saveDownloaded(root(), games: [game("g", name: "Saved")])
    let repo = fakeRepo()
    let device = DeviceLedger(userId: { "u" }, queue: repo.ledgerQueue, remote: SilentRemote(), store: store)

    let started = ContinuousClock.now
    await device.start()
    let games = try await repo.games()
    let elapsed = ContinuousClock.now - started

    #expect(games.map(\.name) == ["Saved"])
    #expect(elapsed < .seconds(1))
  }

  @Test func withNothingSavedTheCopyIsNotAttachedUntilItHasDownloaded() async throws {
    let queue = LedgerQueue()
    let remote = CountingRemote()
    let device = DeviceLedger(userId: { "u" }, queue: queue, remote: remote, store: LedgerStore(root: root()))
    await device.start()
    #expect(await queue.current() == nil)
    await device.syncNow()
    #expect(await queue.current() != nil)
  }

  @Test func startingTwiceAtTheSameTimeOpensOneCopy() async throws {
    let store = try await saveDownloaded(root(), games: [game("g")])
    let queue = LedgerQueue()
    let device = DeviceLedger(userId: { "u" }, queue: queue, remote: SilentRemote(), store: store)
    async let a: Void = device.start()
    async let b: Void = device.start()
    _ = await (a, b)
    #expect(await queue.current() != nil)
    #expect(await device.snapshot()?.liveGames.count == 1)
  }

  @Test func aWriteReturnsAtOnceWhenTheServerNeverAnswers() async throws {
    let store = try await saveDownloaded(root(), games: [game("g")])
    let sync = LedgerSync(userId: "u", store: store, remote: SilentRemote())
    await sync.open()
    let (action, renamed) = rename("g", to: "Mine")

    let started = ContinuousClock.now
    try await sync.enqueue(action, games: [renamed])
    sync.syncInBackground()
    let elapsed = ContinuousClock.now - started

    #expect(elapsed < .seconds(1))
    #expect(await sync.current.liveGames.first?.name == "Mine")
    #expect(await sync.current.pendingCount == 1)
  }

  @Test func theCallbackFiresWhenTheBackgroundUploadEnds() async throws {
    let store = try await saveDownloaded(root(), games: [game("g")])
    let remote = CountingRemote()
    let sync = LedgerSync(userId: "u", store: store, remote: remote)
    await sync.open()
    let (action, renamed) = rename("g", to: "Mine")
    try await sync.enqueue(action, games: [renamed])

    await confirmation { done in
      let finished = AsyncStream<Void>.makeStream()
      sync.syncInBackground { finished.continuation.yield() }
      for await _ in finished.stream {
        done()
        break
      }
    }
    #expect(await remote.sent == [action.id])
    #expect(await sync.current.pendingCount == 0)
  }

  @Test func aChangeMadeDuringAnUploadIsSentInTheSameRun() async throws {
    let store = try await saveDownloaded(root(), games: [game("g")])
    let remote = CountingRemote()
    let sync = LedgerSync(userId: "u", store: store, remote: remote)
    await sync.open()

    let (first, firstGame) = rename("g", to: "First")
    try await sync.enqueue(first, games: [firstGame])
    await remote.holdNextApply()
    let running = Task { await sync.sync() }
    while await remote.sent.isEmpty { await Task.yield() }
    // The run is busy uploading the first change; a change made now would have waited for the next trigger.
    let (late, lateGame) = rename("g", to: "Late")
    try await sync.enqueue(late, games: [lateGame])
    #expect(await sync.sync() == .synced)  // returns at once, asks for another pass
    await remote.release()
    _ = await running.value

    #expect(await remote.sent == [first.id, late.id])
    #expect(await sync.current.pendingCount == 0)
  }

  @Test func theStoreKnowsAtOnceWhetherACopyIsSaved() async throws {
    let dir = root()
    let store = LedgerStore(root: dir)
    #expect(!store.hasSavedCopy(userId: "u"))
    var ledger = LocalLedger(userId: "u")
    ledger.merge(serverGames: [game("g")])
    try await store.save(ledger)
    #expect(store.hasSavedCopy(userId: "u"))
    try await store.erase(userId: "u")
    #expect(!store.hasSavedCopy(userId: "u"))
  }
}
