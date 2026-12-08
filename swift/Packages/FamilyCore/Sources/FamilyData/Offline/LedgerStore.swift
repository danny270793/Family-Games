import FamilyCore
import Foundation

/// Keeps each user's `LocalLedger` in a JSON file under Application Support:
/// `family_local/<userId>/ledger.json`. Writes are atomic, so a crash never
/// leaves half a file. A file that cannot be read is moved aside, not deleted,
/// and the user starts from the server again.
public actor LedgerStore {
  public static let shared = LedgerStore()

  private let root: URL

  public init(root: URL? = nil) {
    self.root =
      root
      ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("family_local", isDirectory: true)
  }

  private nonisolated static func folderURL(root: URL, userId: String) -> URL {
    let safe = userId.replacingOccurrences(of: #"[^a-zA-Z0-9_\-]"#, with: "_", options: .regularExpression)
    return root.appendingPathComponent(safe, isDirectory: true)
  }

  private nonisolated static func fileURL(root: URL, userId: String) -> URL {
    folderURL(root: root, userId: userId).appendingPathComponent("ledger.json")
  }

  private func folder(_ userId: String) throws -> URL {
    let dir = Self.folderURL(root: root, userId: userId)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func file(_ userId: String) throws -> URL {
    try folder(userId).appendingPathComponent("ledger.json")
  }

  /// Whether a ledger file exists for [userId]. Cheap and synchronous, so a screen can know at
  /// launch that saved data is coming and skip its loader.
  public nonisolated func hasSavedCopy(userId: String) -> Bool {
    FileManager.default.fileExists(atPath: Self.fileURL(root: root, userId: userId).path)
  }

  /// The saved ledger for [userId], or an empty one when there is none.
  public func load(userId: String) -> LocalLedger {
    guard let url = try? file(userId), FileManager.default.fileExists(atPath: url.path) else {
      return LocalLedger(userId: userId)
    }
    do {
      var ledger = try JSONDecoder().decode(LocalLedger.self, from: Data(contentsOf: url))
      ledger.userId = userId
      return ledger
    } catch {
      FamilyLog.error("local ledger unreadable, moved aside", error)
      let aside = url.deletingLastPathComponent().appendingPathComponent("ledger.unreadable.json")
      try? FileManager.default.removeItem(at: aside)
      try? FileManager.default.moveItem(at: url, to: aside)
      return LocalLedger(userId: userId)
    }
  }

  /// Writes [ledger] for its user. Throws if the disk write fails, so the caller can tell the user.
  public func save(_ ledger: LocalLedger) throws {
    guard let userId = ledger.userId, !userId.isEmpty else { return }
    let data = try JSONEncoder().encode(ledger)
    try data.write(to: try file(userId), options: .atomic)
  }

  /// Sign-out: erases everything kept for [userId], including unsent changes.
  public func erase(userId: String) throws {
    let dir = try folder(userId)
    if FileManager.default.fileExists(atPath: dir.path) {
      try FileManager.default.removeItem(at: dir)
    }
  }
}
