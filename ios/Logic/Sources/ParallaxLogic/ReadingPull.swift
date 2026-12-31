/// A fresh drag at rest at the end of an article can advance. Momentum never can.
public struct ReadingPull: Equatable, Sendable {
  public private(set) var armed = false
  private var tracking = false

  public init() {}

  public mutating func begin(atEnd: Bool) {
    tracking = atEnd
    armed = false
  }

  public mutating func move(upward distance: Double) {
    guard tracking else { return }
    if distance < -12 { tracking = false }
    armed = tracking && distance >= (armed ? 48 : 64)
  }

  public mutating func release() -> Bool {
    defer { self = ReadingPull() }
    return armed
  }
}
