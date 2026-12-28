import ParallaxLogic
import Testing

@Test func tableRecognizesBoundariesAndEscapes() throws {
  var table = try #require(
    ReplyTable(header: "| Route | Distance | Time |", divider: "|:---|---:|:-:|"))
  #expect(table.headings.map { String($0.characters) } == ["Route", "Distance", "Time"])
  let accepted7 = table.append(#"| Hill \| Lake | 5 km | |"#)
  #expect(accepted7)
  let accepted8 = table.append("Ridge | 7 km | 90 min")
  #expect(accepted8)
  let accepted9 = table.append("Afterwards")
  #expect(!accepted9)
  let accepted10 = table.append("| Incomplete | 4 |")
  #expect(!accepted10)
  #expect(
    table.rows.map { $0.map { String($0.characters) } } == [
      ["Hill | Lake", "5 km", ""], ["Ridge", "7 km", "90 min"],
    ])
}

@Test func proseWithPipesIsNotATable() {
  #expect(ReplyTable(header: "A | B", divider: "yes | no") == nil)
  #expect(ReplyTable(header: "A | B", divider: "---") == nil)
  #expect(ReplyTable(header: "A | B", divider: "--|:") == nil)
  #expect(ReplyTable(header: "A | B", divider: "--|--|--") == nil)
}
