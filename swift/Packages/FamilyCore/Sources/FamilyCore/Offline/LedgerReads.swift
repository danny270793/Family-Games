import Foundation

/// What the sync screen shows for the rows of an action, from the device copy or from the
/// server's copy of the game. Pure functions.
public enum LedgerReads {
  public struct Line: Equatable, Sendable {
    public var title: String
    public var detail: String

    public init(title: String, detail: String) {
      self.title = title
      self.detail = detail
    }
  }

  /// One line for [item], read from [game] (nil when that version does not have the row).
  public static func line(_ item: LedgerItem, in game: FamilyGame?) -> Line? {
    guard let game else { return nil }
    switch item.entity {
    case .game:
      return Line(title: game.name, detail: game.description)
    case .match:
      guard let match = game.matches.first(where: { $0.id == item.id }) else { return nil }
      let scores = match.scores.sorted { $0.points > $1.points }
        .map { "\($0.email.split(separator: "@").first.map(String.init) ?? $0.email) \($0.points)" }
        .joined(separator: ", ")
      return Line(title: game.name, detail: scores)
    case .member:
      guard let member = game.members.first(where: { $0.id == item.id }) else { return nil }
      return Line(title: game.name, detail: member.email)
    }
  }
}
