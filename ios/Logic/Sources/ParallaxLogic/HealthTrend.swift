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

  public init(_ days: [HealthDay], field: KeyPath<HealthDay, Double?>) {
    readings = days.compactMap { day in
      day[keyPath: field].map { Point(start: day.id, end: day.id, value: $0) }
    }
    average = days.mean(field)
    guard days.count > HealthSpan.month.rawValue else {
      interval = "Daily readings"
      points = readings
      return
    }
    let monthly = days.count > HealthSpan.quarter.rawValue
    interval = monthly ? "Monthly averages" : "7-day averages"
    let calendar = Calendar(identifier: .gregorian)
    let groups = Dictionary(grouping: days.indices) { i in
      monthly
        ? calendar.component(.month, from: days[i].id) + 12
          * calendar.component(.year, from: days[i].id) : i / 7
    }
    points = groups.keys.sorted().compactMap { key in
      guard let indices = groups[key], let start = indices.first, let end = indices.last,
        let mean = indices.map({ days[$0] }).mean(field)
      else { return nil }
      return Point(start: days[start].id, end: days[end].id, value: mean)
    }
  }
}
