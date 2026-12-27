import ActivityKit
import Foundation

struct TrainingActivity: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    let sets: Int
    let lastSet: Date
    var elapsedStart: Date?
    var paused: Date?
  }
  let start: Date
}
