import Foundation

/// Holds the device ledger for the repository. Empty until the app attaches one
/// after sign-in; while it is empty the repository keeps its direct path.
public actor LedgerQueue {
  private var sync: LedgerSync?
  private var onChange: (@Sendable () -> Void)?

  public init() {}

  public func attach(_ sync: LedgerSync?) { self.sync = sync }

  public func current() -> LedgerSync? { sync }

  /// The app's callback for "the device copy changed in the background" (an upload ended, a
  /// download brought changes). The screens reload from the copy when it fires.
  public func setOnChange(_ handler: (@Sendable () -> Void)?) { onChange = handler }

  /// Tells the app that background work ended.
  public func notifyChange() { onChange?() }
}
