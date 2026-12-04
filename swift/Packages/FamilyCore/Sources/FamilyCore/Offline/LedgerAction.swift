import Foundation

/// One row written by a user action. The server applies all items of an action
/// in a single transaction (`fg_apply_action`), in array order.
public struct LedgerItem: Codable, Hashable, Sendable {
  public enum Entity: String, Codable, Sendable { case game, member, match }
  public enum Op: String, Codable, Sendable { case upsert, delete }

  public var entity: Entity
  public var op: Op
  public var id: String
  /// The game this row belongs to (the game itself for a game item). Not sent as a column:
  /// the device uses it to find the rows to show in a conflict.
  public var gameId: String?
  /// The `updatedAt` this device last saw on the server, or nil for a new row.
  public var base: Date?
  /// The full row to write (upsert only). Keys are the column names `fg_apply_action` reads.
  public var row: [String: JSONValue]?
  /// The columns the user changed. Only these are written, so an edit of one field does not
  /// undo an edit of another made elsewhere. Nil writes the whole row (creates).
  public var fields: [String]?
  /// "Keep mine" on a row deleted elsewhere: write it and bring it back.
  public var restore: Bool?

  public init(
    entity: Entity, op: Op, id: String, gameId: String? = nil, base: Date? = nil, row: [String: JSONValue]? = nil,
    fields: [String]? = nil, restore: Bool? = nil
  ) {
    self.entity = entity
    self.op = op
    self.id = id
    self.gameId = gameId
    self.base = base
    self.row = row
    self.fields = fields
    self.restore = restore
  }
}

/// A JSON value that keeps its type, so `null` clears a column and numbers stay numbers.
public indirect enum JSONValue: Codable, Hashable, Sendable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  public init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() {
      self = .null
    } else if let b = try? c.decode(Bool.self) {
      self = .bool(b)
    } else if let n = try? c.decode(Double.self) {
      self = .number(n)
    } else if let s = try? c.decode(String.self) {
      self = .string(s)
    } else if let a = try? c.decode([JSONValue].self) {
      self = .array(a)
    } else {
      self = .object(try c.decode([String: JSONValue].self))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .null: try c.encodeNil()
    case .bool(let b): try c.encode(b)
    case .number(let n): try c.encode(n)
    case .string(let s): try c.encode(s)
    case .array(let a): try c.encode(a)
    case .object(let o): try c.encode(o)
    }
  }
}

/// What the user did once, as the server receives it. Queued on the device until sent.
public struct LedgerAction: Codable, Identifiable, Hashable, Sendable {
  public enum Status: String, Codable, Sendable {
    /// Waiting to be sent (also the state while offline).
    case pending
    /// The server refused the action; the user has to decide.
    case conflict
  }

  /// Also the idempotency key: sending the same action twice writes once.
  public var id: UUID
  /// What the user did, for the sync screen (a short English tag such as "save match").
  public var label: String
  public var items: [LedgerItem]
  public var status: Status
  /// Ids of the rows that changed on the server (set when `status == .conflict`).
  public var conflictIds: [String]
  public var createdAt: Date

  public init(
    id: UUID = UUID(), label: String, items: [LedgerItem], status: Status = .pending, conflictIds: [String] = [],
    createdAt: Date = .now
  ) {
    self.id = id
    self.label = label
    self.items = items
    self.status = status
    self.conflictIds = conflictIds
    self.createdAt = createdAt
  }
}

/// ISO-8601 with fractional seconds, which Postgres `timestamptz` reads exactly.
public enum LedgerDates {
  /// A version (a row's updatedAt) that survives being written back as text with milliseconds.
  ///
  /// A `Date` is a floating point number, so a server time like `.592` can sit a hair below
  /// it (`.59199999`), and writing it back cuts it to `.591`: one millisecond older than the
  /// server's copy. This rounds to the nearest millisecond and sits 0.2 ms above it, so
  /// cutting to milliseconds gives that value.
  public static func version(_ date: Date) -> Date {
    Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000 + 0.0002)
  }

  public static func string(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: date)
  }
}
