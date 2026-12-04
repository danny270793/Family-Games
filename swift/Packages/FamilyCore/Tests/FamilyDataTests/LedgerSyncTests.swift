import FamilyCore
import Foundation
import Testing

@testable import FamilyData

private let when = Date(timeIntervalSince1970: 1_800_000_000)

private func root() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent("family-sync-\(UUID().uuidString)", isDirectory: true)
}

private func game(_ id: String, name: String = "G") -> FamilyGame {
  FamilyGame(
    id: id, name: name, type: .other, description: "", createdBy: "u",
    members: [GameMember(id: "m-\(id)", userId: "u", email: "u@x.com")], matches: [], createdAt: when, updatedAt: when)
}

private func rename(_ id: String, to name: String, base: Date? = when) -> (LedgerAction, FamilyGame) {
  let item = LedgerItem(
    entity: .game, op: .upsert, id: id, gameId: id, base: base,
    row: LedgerBuilders.gameRow(name: name, type: .other, description: ""), fields: ["name"])
  return (LedgerAction(label: name, items: [item]), game(id, name: name))
}

/// A server that answers from a script, and records what it received.
private actor FakeRemote: LedgerRemote {
  var pullError: Error?
  var outcomes: [Result<ApplyOutcome, Error>] = []
  var serverGames: [FamilyGame] = []
  private(set) var sent: [UUID] = []
  /// The base of the first item of each action, as it was when sent.
  private(set) var sentBases: [Date?] = []

  func setServer(_ games: [FamilyGame]) { serverGames = games }

  func script(pull: Error? = nil, outcomes: [Result<ApplyOutcome, Error>]) {
    pullError = pull
    self.outcomes = outcomes
  }

  func pullLedger() async throws -> [FamilyGame] {
    if let pullError { throw pullError }
    return serverGames
  }

  func apply(_ action: LedgerAction) async throws -> ApplyOutcome {
    sent.append(action.id)
    sentBases.append(action.items.first?.base)
    guard !outcomes.isEmpty else { return .applied(stamps: [:]) }
    return try outcomes.removeFirst().get()
  }
}

@Suite struct LedgerSyncTests {
  private func make(_ remote: FakeRemote, _ dir: URL = root()) async -> LedgerSync {
    let sync = LedgerSync(userId: "u", store: LedgerStore(root: dir), remote: remote)
    await sync.open()
    return sync
  }

  @Test func queuedActionsAreSentAndLeaveTheOutbox() async throws {
    let remote = FakeRemote()
    await remote.setServer([game("g")])
    let sync = await make(remote)
    let (a, g) = rename("g", to: "New")
    try await sync.enqueue(a, games: [g])
    #expect(await sync.sync() == .synced)
    #expect(await sync.current.outbox.isEmpty)
    #expect(await remote.sent == [a.id])
  }

  @Test func offlineKeepsTheQueueOnTheDevice() async throws {
    let remote = FakeRemote()
    await remote.script(pull: URLError(.notConnectedToInternet), outcomes: [])
    let sync = await make(remote)
    let (a, g) = rename("g", to: "New")
    try await sync.enqueue(a, games: [g])
    #expect(await sync.sync() == .offline)
    #expect(await sync.current.pendingCount == 1)
    #expect(await sync.current.lastPulledAt == nil)
    #expect(await sync.current.liveGame("g")?.name == "New")
  }

  @Test func losingTheConnectionMidWayStopsAndKeepsTheRest() async throws {
    let remote = FakeRemote()
    await remote.setServer([game("g")])
    await remote.script(outcomes: [.success(.applied(stamps: [:])), .failure(URLError(.networkConnectionLost))])
    let sync = await make(remote)
    for name in ["one", "two", "three"] {
      let (a, g) = rename("g", to: name)
      try await sync.enqueue(a, games: [g])
    }
    #expect(await sync.sync() == .offline)
    #expect(await sync.current.outbox.map(\.label) == ["two", "three"])
  }

  @Test func theQueueSurvivesARestart() async throws {
    let dir = root()
    let remote = FakeRemote()
    let first = await make(remote, dir)
    let (a, g) = rename("g", to: "New")
    try await first.enqueue(a, games: [g])
    let second = await make(remote, dir)
    #expect(await second.current.outbox.map(\.id) == [a.id])
  }

  @Test func aDuplicateAnswerClearsTheAction() async throws {
    let remote = FakeRemote()
    await remote.setServer([game("g")])
    await remote.script(outcomes: [.success(.duplicate)])
    let sync = await make(remote)
    let (a, g) = rename("g", to: "New")
    try await sync.enqueue(a, games: [g])
    #expect(await sync.sync() == .synced)
    #expect(await sync.current.outbox.isEmpty)
  }

  @Test func aConflictStopsTheRunAndLaterActionsWait() async throws {
    let remote = FakeRemote()
    await remote.setServer([game("g", name: "Theirs")])
    await remote.script(outcomes: [.success(.conflict(ids: ["g"]))])
    let sync = await make(remote)
    for name in ["one", "two"] {
      let (a, g) = rename("g", to: name)
      try await sync.enqueue(a, games: [g])
    }
    #expect(await sync.sync() == .needsAttention(conflicts: 1))
    #expect(await remote.sent.count == 1)
    let ledger = await sync.current
    #expect(ledger.outbox[0].status == .conflict)
    #expect(ledger.serverGame("g")?.name == "Theirs")
  }

  @Test func keepMineSendsTheActionAgainAndRestoresIt() async throws {
    let remote = FakeRemote()
    await remote.setServer([game("g")])
    await remote.script(outcomes: [.success(.conflict(ids: ["g"]))])
    let sync = await make(remote)
    let (a, g) = rename("g", to: "Mine")
    try await sync.enqueue(a, games: [g])
    _ = await sync.sync()
    try await sync.keepMine(a.id)
    #expect(await sync.sync() == .synced)
    #expect(await sync.current.outbox.isEmpty)
    #expect(await remote.sentBases == [when, nil])
  }

  @Test func useTheOtherVersionDropsMyChangeAndKeepsTheServers() async throws {
    let remote = FakeRemote()
    await remote.setServer([game("g", name: "Theirs")])
    await remote.script(outcomes: [.success(.conflict(ids: ["g"]))])
    let sync = await make(remote)
    let (a, g) = rename("g", to: "Mine")
    try await sync.enqueue(a, games: [g])
    _ = await sync.sync()
    try await sync.useServer(a.id)
    #expect(await sync.current.outbox.isEmpty)
    #expect(await sync.current.liveGame("g")?.name == "Theirs")
  }

  @Test func eachActionIsReadFromTheQueueRightBeforeItIsSent() async throws {
    let stamp = when.addingTimeInterval(500)
    let remote = FakeRemote()
    await remote.setServer([game("g")])
    await remote.script(outcomes: [.success(.applied(stamps: ["g": stamp])), .success(.applied(stamps: [:]))])
    let sync = await make(remote)
    let (a, g1) = rename("g", to: "one")
    let (b, g2) = rename("g", to: "two")
    try await sync.enqueue(a, games: [g1])
    try await sync.enqueue(b, games: [g2])
    _ = await sync.sync()
    #expect(await remote.sentBases == [when, stamp])
  }

  @Test func theLedgerIsNotAttachedUntilItHasPulled() async throws {
    let remote = FakeRemote()
    await remote.script(pull: URLError(.notConnectedToInternet), outcomes: [])
    let sync = await make(remote)
    _ = await sync.sync()
    #expect(await sync.current.lastPulledAt == nil)
    await remote.script(outcomes: [])
    await remote.setServer([game("g")])
    _ = await sync.sync()
    #expect(await sync.current.lastPulledAt != nil)
  }
}
