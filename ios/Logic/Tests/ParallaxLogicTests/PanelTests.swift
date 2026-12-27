import Foundation
import ParallaxLogic
import Testing

private func decode(
  _ n: Int, kind: String = "chart", point: [String: Any] = ["label": "A", "value": 2]
) throws -> Panel {
  let args: [String: Any] = [
    "kind": kind, "title": "Example", "items": Array(repeating: point, count: n),
  ]
  let json = try JSONSerialization.data(withJSONObject: args)
  return try JSONDecoder().decode(Panel.self, from: json)
}

@Test(arguments: 1...30)
func everyChartSizeHasValidLabels(_ length: Int) throws {
  let panel = try decode(length)
  let labels = panel.axisLabels
  #expect(labels.first == 0)
  #expect(labels.last == length - 1)
  #expect(labels == Set(labels).sorted())
  #expect(labels.count == min(4, length))
  #expect(panel.selectedIndex(nil) == length - 1)
  #expect(panel.selectedIndex(Int.min) == 0)
  #expect(panel.selectedIndex(Int.max) == length - 1)
  for i in panel.items.indices { #expect(panel.selectedIndex(i) == i) }
}

@Test func malformedPanelsNeverReachTheRenderer() {
  #expect(throws: DecodingError.self) { try decode(0) }
  #expect(throws: DecodingError.self) { try decode(31) }
  #expect(throws: DecodingError.self) { try decode(1, kind: "script") }
  #expect(throws: DecodingError.self) { try decode(1, point: ["label": "missing measurement"]) }
  #expect(throws: DecodingError.self) { try decode(1, point: ["label": "", "value": 42]) }
  #expect(throws: DecodingError.self) {
    try decode(1, point: ["label": "overflow", "value": 1.0e13])
  }
  #expect(throws: DecodingError.self) {
    try decode(1, kind: "list", point: ["label": String(repeating: "🍋", count: 181)])
  }
}
@Test func validExtremes() throws {
  let list = try decode(30, kind: "list", point: ["label": String(repeating: "🫒", count: 180)])
  #expect(list.kind == .list && list.items[0].value == nil)
  for n in [-1.0e12, 0.0, 1.0e12] {
    let chart = try decode(1, point: ["label": "°C", "value": n])
    #expect(chart.items[0].value == n)
  }
}
