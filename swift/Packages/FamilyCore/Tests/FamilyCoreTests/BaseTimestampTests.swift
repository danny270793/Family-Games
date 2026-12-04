import FamilyCore
import Foundation
import Testing

/// The version a row was last seen at goes from the server's text, to a `Date` (a floating
/// point number), and back to text in the RPC payload. It must come back as the same
/// millisecond the server has, or every edit would look like a change made elsewhere.
@Suite struct BaseTimestampTests {
  @Test func theBaseKeepsTheMillisecondTheServerHas() throws {
    var wrong: [String] = []
    for ms in 0..<1000 {
      let raw = "2026-12-03T19:16:37.\(String(format: "%03d", ms))827+00:00"
      let date = try #require(parseTimestamp(raw))
      let sent = LedgerDates.string(LedgerDates.version(date))
      let expected = String(raw.prefix(23)) + "Z"
      if sent != expected { wrong.append("\(raw) -> \(sent)") }
    }
    #expect(wrong.isEmpty, "\(wrong.count) of 1000 changed millisecond, first: \(wrong.first ?? "")")
  }

  @Test func parsesMicrosecondsAndOffsets() throws {
    let a = try #require(parseTimestamp("2026-12-03T19:16:37.123456+00:00"))
    let b = try #require(parseTimestamp("2026-12-03T19:16:37.123456Z"))
    let c = try #require(parseTimestamp("2026-12-03 19:16:37"))
    #expect(a == b)
    #expect(abs(a.timeIntervalSince(c) - 0.123) < 0.001)
  }
}
