import Foundation

enum Daily {
  static let lines = [
    "The last train carries the first light.",
    "How much of a place can you recognise by sound?",
    "There’s a second city in the windows of the first.",
    "What did you walk past twice today?",
    "A map of a river is a drawing of time.",
    "Listen for the moment the room changes.",
    "Imagine the same scene from the other side of the street.",
  ]
  static func line(_ date: Date) -> String {
    lines[(Calendar.current.ordinality(of: .day, in: .year, for: date) ?? 1) % lines.count]
  }
}
