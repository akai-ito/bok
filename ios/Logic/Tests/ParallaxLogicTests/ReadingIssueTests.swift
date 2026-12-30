import Foundation
import Testing
@testable import ParallaxLogic

@Test func oneSectionDoesNotBorrowSomeOtherNeighbour() {
  let section = IssueSection(key: "a", title: "A", reason: "", ids: ["a","b","c","d"])
  func lay(_ ids: Set<String>, _ wide: Bool = true) -> [[String]] {
    section.rows(visible: ids, partners: ["b":"c"], wide: wide)
  }
  #expect(lay(["a","b","c","d"]) == [["a"],["b","c"],["d"]])
  #expect(lay(["a","c","d"]) == [["a"],["c"],["d"]])
  #expect(lay(["b","c"], false) == [["b"],["c"]])
  #expect(lay([]).isEmpty)
}

@Test func tenNewStoriesSurviveAReturnWithoutRelabellingTheBacklog() throws {
  var state = IssueVisit()
  #expect(state.arrive(["first":"2026-01-01"]).isEmpty)
  state.anchor = "first"
  state.chapters["first"] = 2
  var next = try JSONDecoder().decode(IssueVisit.self, from: JSONEncoder().encode(state))
  let fresh = Dictionary(uniqueKeysWithValues: (1...10).map { ("s\($0)", "2026-01-02") })
  #expect(next.arrive(fresh).count == 10)
  #expect(next.anchor == "first" && next.chapters["first"] == 2)
  #expect(next.arrive(fresh).isEmpty)
  #expect(next.arrive(["first":"2026-01-03"]) == ["first"])
}
