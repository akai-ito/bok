import Foundation
import ParallaxLogic
import Testing

@Test func bookmarksSendOnlyTheOriginalID() throws {
  func fields(_ reference: SavedReference) throws -> [String: String] {
    try JSONDecoder().decode([String: String].self, from: JSONEncoder().encode(reference))
  }
  let turn = UUID()
  #expect(try fields(.turn(turn)) == ["turn_id": turn.uuidString.lowercased()])
  #expect(try fields(.quote("Opaque-42")) == ["quote_id": "Opaque-42"])
}
