import FamilyCore
import Foundation
import Testing

@testable import FamilyData

private func root() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent("family-store-\(UUID().uuidString)", isDirectory: true)
}

@Suite struct LedgerStoreTests {
  @Test func aMissingFileGivesAnEmptyLedgerForThatUser() async {
    let ledger = await LedgerStore(root: root()).load(userId: "u1")
    #expect(ledger.userId == "u1")
    #expect(ledger.games.isEmpty)
  }

  @Test func whatWasSavedComesBack() async throws {
    let store = LedgerStore(root: root())
    var ledger = LocalLedger(userId: "u1")
    ledger.enqueue(LedgerAction(label: "x", items: [LedgerItem(entity: .game, op: .delete, id: "g", gameId: "g")]))
    try await store.save(ledger)
    #expect(await store.load(userId: "u1") == ledger)
  }

  @Test func eachUserHasHisOwnCopy() async throws {
    let store = LedgerStore(root: root())
    var a = LocalLedger(userId: "a")
    a.enqueue(LedgerAction(label: "x", items: []))
    try await store.save(a)
    #expect(await store.load(userId: "b").outbox.isEmpty)
  }

  @Test func anUnreadableFileIsMovedAsideNotDeleted() async throws {
    let dir = root()
    let store = LedgerStore(root: dir)
    try await store.save(LocalLedger(userId: "u1"))
    let file = dir.appendingPathComponent("u1/ledger.json")
    try Data("not json".utf8).write(to: file)
    let ledger = await store.load(userId: "u1")
    #expect(ledger.outbox.isEmpty)
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("u1/ledger.unreadable.json").path))
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @Test func eraseRemovesTheUsersFilesIncludingUnsentChanges() async throws {
    let dir = root()
    let store = LedgerStore(root: dir)
    var ledger = LocalLedger(userId: "u1")
    ledger.enqueue(LedgerAction(label: "x", items: []))
    try await store.save(ledger)
    try await store.erase(userId: "u1")
    #expect(await store.load(userId: "u1").outbox.isEmpty)
  }
}
