import ParallaxLogic
import Testing

@Suite struct NotebookMentionsTests {
  @Test func distinguishNamesFromLongerNamesPathsAndAddresses() {
    let titles = ["a": "Alex", "b": "Renée North", "c": "Jo"]
    let body = "Alexandra /Alex Alex@example.invalid Jo. Renee North’s page."
    #expect(NotebookMentions.references(titles, in: body, explicit: []) == ["b"])
    #expect(NotebookMentions.references(titles, in: "With Alex.", explicit: ["c"]) == ["a", "c"])
  }

  @Test func sharedTitleRequiresAnExplicitLink() {
    let titles = ["a": "Alex", "b": "ALEX"]
    #expect(NotebookMentions.references(titles, in: "Alex", explicit: []) == [])
    #expect(NotebookMentions.references(titles, in: "Alex", explicit: ["b", "other"]) == ["b"])
  }

  @Test func aGroupCanHaveDigitsInItsTitle() {
    let titles = ["group": "R42", "number": "2028"]
    #expect(NotebookMentions.references(titles, in: "See R42 in 2028", explicit: []) == ["group"])
  }
}
