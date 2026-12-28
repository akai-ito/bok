import Testing
import ParallaxLogic

struct ContactMatchTests {
  @Test func secondFieldDisambiguatesSharedNumber() {
    #expect(ContactMatch.candidates([["one", "two"], [], ["two"]]) == ["two"])
    #expect(ContactMatch.candidates([[], ["one"]]) == ["one"])
    #expect(ContactMatch.candidates([[]]).isEmpty)
  }

  @Test func conflictingRecordsStaySeparate() {
    #expect(ContactMatch.candidates([["one"], ["two"]]) == ["one", "two"])
    #expect(ContactMatch.candidates([["one", "two"]]) == ["one", "two"])
  }

  @Test func nameComparisonUsesTheWholeField() {
    #expect(ContactMatch.name("  Renée   North  ") == ContactMatch.name("RENEE NORTH"))
    #expect(ContactMatch.name("Alex") != ContactMatch.name("Alexandra"))
  }
}
