public struct LevelTrack: Sendable {
  private let intervals: Double
  private let start: Double
  private let span: Double

  public init(count: Int, width: Double, thumb: Double) {
    intervals = Double(max(1, count - 1))
    start = min(thumb, width) * 0.5
    span = max(0, width - 2 * start)
  }

  public func center(_ index: Int) -> Double {
    start + span * Double(index) / intervals
  }

  public func index(at x: Double) -> Int {
    guard span > 0 else { return 0 }
    return Int((max(0, min(span, x - start)) * intervals / span).rounded())
  }
}
