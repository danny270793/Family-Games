import FamilyCore
import Testing

@Test func storedTypesMapToTheirGameType() {
  #expect(GameType(storage: "seven_wonders") == .sevenWonders)
  #expect(GameType(storage: "ranking") == .ranking)
  #expect(GameType(storage: "other") == .other)
  #expect(GameType(storage: "unknown") == .other)
}
