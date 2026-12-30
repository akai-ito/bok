import Foundation
import ParallaxLogic

extension Date {
  // The wire format uses local Gregorian dates regardless of the user's display calendar.
  var dayID: String {
    let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: self)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }
}

struct CalendarEntry: Identifiable, Sendable {
  var id: String { item.id }
  let item: Item
  let start: Date
  var cancelled = false
  var tentative = false
  var end: Date?
  var duration: Double?
  var time = ""
  var location = ""
}

struct SetMeasure: Hashable, Sendable {
  let exercise, unit: String
  let weight: Double?
  var name: String {
    if let weight, weight > 0 { return exercise + " · " + weight.formatted() + " kg" }
    return exercise
  }
}

struct SetDay: Sendable {
  var count = 0
  var total = 0.0
  var best = 0.0
}

// Workout history and calendar rows share the same set measurements.
private struct CalendarRecord: Decodable, Sendable {
  struct Extra: Decodable, Sendable {
    struct LoggedSet: Decodable, Sendable {
      let exercise, unit: String
      let amount: Double
      let weight: Double?
    }
    let status: String?
    let duration: Double?
    let sets: [LoggedSet]?
  }
  let item: Item
  let extra: Extra?
  private enum Key: CodingKey { case meta }
  init(from decoder: Decoder) throws {
    item = try Item(from: decoder)
    extra = try decoder.container(keyedBy: Key.self).decodeIfPresent(Extra.self, forKey: .meta)
  }
}

struct CalendarIndex: Sendable {
  struct Day: Sendable {
    var events: [CalendarEntry] = []
    var logs: [CalendarEntry] = []
  }
  var days: [Date: Day] = [:]
  var exercises: [SetMeasure: [Date: SetDay]] = [:]

  fileprivate mutating func populate(_ rows: [CalendarRecord], window: HealthWindow) throws {
    let cal = window.calendar
    let plain = DateFormatter()
    plain.locale = Locale(identifier: "en_US_POSIX")
    plain.calendar = cal
    plain.timeZone = cal.timeZone
    plain.dateFormat = "yyyy-MM-dd"
    let stamp = ISO8601DateFormatter()
    let fraction = ISO8601DateFormatter()
    fraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    func parse(_ value: String) -> Date? {
      if value.count == 10 { return plain.date(from: value) }
      return stamp.date(from: value) ?? fraction.date(from: value)
    }
    for record in rows {
      try Task.checkCancellation()
      let row = record.item
      guard let start = parse(row.date) else { continue }
      let first = cal.startOfDay(for: start)
      var entry = CalendarEntry(item: row, start: start)
      if row.kind == "event" {
        let end = row.meta?.end.flatMap(parse)
        let allDay = row.date.count == 10
        let stop = end.flatMap { $0 > start ? $0 : nil } ?? start.addingTimeInterval(1)
        guard first < window.end, stop > window.start else { continue }
        entry.end = end
        entry.cancelled = record.extra?.status?.lowercased() == "cancelled"
        entry.tentative = record.extra?.status?.lowercased() == "tentative"
        if allDay {
          entry.time = "All day"
          if let last = cal.date(byAdding: .day, value: -1, to: stop), last > first {
            entry.time += " through " + last.formatted(.dateTime.month().day())
          }
        } else {
          entry.time = start.formatted(date: .omitted, time: .shortened)
          if let end, end > start {
            entry.time += " – " + end.formatted(date: .omitted, time: .shortened)
            if !cal.isDate(start, inSameDayAs: end) {
              entry.time += " · " + end.formatted(.dateTime.month().day())
            }
          }
        }
        // The calendar body contains the provider's time, optional location, and status.
        var lines = row.body.components(separatedBy: "\n")
        if let status = record.extra?.status, lines.last?.lowercased() == status.lowercased() {
          lines.removeLast()
        }
        if let begin = lines.first, begin == "All day" || begin.contains(" – ") {
          lines.removeFirst()
        }
        entry.location = lines.joined(separator: "\n")
        // End is exclusive. Midnight belongs to the following day even across DST changes.
        var day = max(window.start, first)
        while day < min(stop, window.end) {
          days[day, default: Day()].events.append(entry)
          guard let next = cal.date(byAdding: .day, value: 1, to: day), next > day else { break }
          day = next
        }
      } else if row.kind == "workout", first >= window.start, first < window.end {
        entry.duration = record.extra?.duration
        days[first, default: Day()].logs.append(entry)
        for set in record.extra?.sets ?? [] {
          let key = SetMeasure(exercise: set.exercise, unit: set.unit, weight: set.weight)
          var bucket = exercises[key]?[first] ?? SetDay()
          bucket.count += 1
          bucket.total += set.amount
          bucket.best = max(bucket.best, set.amount)
          exercises[key, default: [:]][first] = bucket
        }
      }
    }
  }
}

extension CalendarIndex {
  @concurrent static func workouts(_ window: HealthWindow, from connection: Connection) async throws
    -> CalendarIndex
  {
    var request = try connection.request(
      "workouts",
      params: [
        "start": window.start.dayID, "end": window.end.dayID,
      ])
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.timeoutInterval = 12
    let (data, response) = try await Connection.session.data(for: request)
    try connection.check(response)
    let rows = try JSONDecoder().decode([CalendarRecord].self, from: data)
    var index = CalendarIndex()
    try index.populate(rows, window: window)
    return index
  }

  @concurrent static func load(_ window: HealthWindow, from connection: Connection?) async throws
    -> CalendarIndex
  {
    guard let connection else {
      throw Failure("Connect a server in Settings to see plans and logged sets.")
    }
    let start = window.calendar.date(byAdding: .day, value: -2, to: window.start)!
    let end = window.calendar.date(byAdding: .day, value: 2, to: window.end)!
    let rows: [CalendarRecord] = try await connection.fetch(
      "calendar", params: ["start": start.dayID, "end": end.dayID])
    var index = CalendarIndex()
    try index.populate(rows, window: window)
    return index
  }
}
