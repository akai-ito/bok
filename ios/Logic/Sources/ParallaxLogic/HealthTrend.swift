import Foundation

/// A reading belongs to its local day. Only days with readings contribute to an average.
public struct HealthTrend: Sendable {
  public struct Point: Identifiable, Sendable {
    public let start, end: Date
    public let value: Double
    public var id: Date { start.addingTimeInterval(end.timeIntervalSince(start) / 2) }
  }
  public let readings, points: [Point]
  public let average: Double?
  public let interval: String

  public init(_ days: [HealthDay], field: KeyPath<HealthDay, Double?>, span: HealthSpan? = nil) {
    readings = days.compactMap { day in
      day[keyPath: field].map { Point(start: day.id, end: day.id, value: $0) }
    }
    average = days.mean(field)
    guard span.map({ $0 == .quarter || $0 == .year }) ?? (days.count > 31) else {
      interval = "Daily readings"
      points = readings
      return
    }
    let monthly = span == .year || (span == nil && days.count > 92)
    interval = monthly ? "Monthly averages" : "Weekly averages"
    var calendar = Calendar(identifier: .gregorian)
    calendar.firstWeekday = 2
    let groups = Dictionary(grouping: days.indices) { i in
      calendar.dateInterval(of: monthly ? .month : .weekOfYear, for: days[i].id)!.start
    }
    points = groups.keys.sorted().compactMap { key in
      guard let indices = groups[key], let start = indices.first, let end = indices.last,
        let mean = indices.map({ days[$0] }).mean(field)
      else { return nil }
      return Point(start: days[start].id, end: days[end].id, value: mean)
    }
  }
}
