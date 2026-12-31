/// A fresh drag at rest at the end of an article can advance. Momentum never can.
public struct ReadingPull: Equatable, Sendable {
  public private(set) var armed = false
  private var tracking = false

  public init() {}

  public mutating func begin(distancePastEnd: Double) {
    tracking = abs(distancePastEnd) <= 5
    armed = false
  }

  public mutating func move(distancePastEnd: Double) {
    guard tracking else { return }
    if distancePastEnd < -8 { tracking = false }
    armed = tracking && distancePastEnd >= (armed ? 46 : 62)
  }

  public mutating func release() -> Bool {
    defer { self = ReadingPull() }
    return armed
  }
}
