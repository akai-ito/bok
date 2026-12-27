import ActivityKit
import Foundation

struct TrainingActivity: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    let sets: Int
    let lastSet: Date
  }
  let start: Date
}
