import Foundation
import HealthKit

extension Date {
  // The wire format uses local Gregorian dates regardless of the user's display calendar.
  var dayID: String {
    let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: self)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }
}

struct DisplayMonth: Sendable, Equatable {
  let calendar: Calendar
  let start, end: Date
  let days: [Date]
  let leading: Int
  let weekdays: [String]

  // The app shell can redraw during streaming. Avoid rebuilding the initial grid each time.
  @MainActor private static var initial = DisplayMonth(.now)
  @MainActor static var current: DisplayMonth {
    let now = Date()
    if now < initial.start || now >= initial.end || initial.calendar.timeZone != TimeZone.current {
      initial = DisplayMonth(now)
    }
    return initial
  }

  init(_ date: Date) {
    var cal = Calendar(identifier: .gregorian)
    cal.locale = .current
    cal.firstWeekday = Calendar.current.firstWeekday
    let first = cal.dateInterval(of: .month, for: date)?.start ?? cal.startOfDay(for: date)
    calendar = cal
    start = first
    end = cal.date(byAdding: .month, value: 1, to: first) ?? first
    leading = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
    let symbols = cal.shortStandaloneWeekdaySymbols
    weekdays = (0..<7).map { symbols[(cal.firstWeekday - 1 + $0) % 7] }
    let count = cal.range(of: .day, in: .month, for: first)?.count ?? 0
    days = (0..<count).compactMap { cal.date(byAdding: .day, value: $0, to: first) }
  }
}

struct CalendarEntry: Identifiable, Sendable {
  var id: String { item.id }
  let item: Item
  let start: Date
  var tentative = false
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

// Only /calendar needs set measurements and the calendar provider's attendance status.
private struct CalendarRecord: Decodable, Sendable {
  struct Extra: Decodable, Sendable {
    struct LoggedSet: Decodable, Sendable {
      let exercise, unit: String
      let amount: Double
      let weight: Double?
    }
    let status: String?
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
    var confirmed = false
  }
  var days: [Date: Day] = [:]
  var events: [CalendarEntry] = []
  var exercises: [SetMeasure: [Date: SetDay]] = [:]
  var logDays = 0

  fileprivate mutating func populate(_ rows: [CalendarRecord], month: DisplayMonth) throws {
    let cal = month.calendar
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
        guard first < month.end, stop > month.start else { continue }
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
        events.append(entry)
        // End is exclusive. Midnight belongs to the following day even across DST changes.
        var day = max(month.start, first)
        while day < min(stop, month.end) {
          days[day, default: Day()].events.append(entry)
          if !entry.tentative { days[day, default: Day()].confirmed = true }
          guard let next = cal.date(byAdding: .day, value: 1, to: day), next > day else { break }
          day = next
        }
      } else if row.kind == "workout", first >= month.start, first < month.end {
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
    logDays = days.values.filter { !$0.logs.isEmpty }.count
  }
}

// Plans and Health can display the same month. Coalesce their reads, and keep only one
// recent result. Changing connections, saving training or pulling to refresh invalidates it.
actor CalendarReader {
  static let shared = CalendarReader()
  struct Key: Hashable, Sendable {
    let month: Date
    let timeZone: TimeZone
    let address: String?
    let account: UUID
    let revision: Int
  }
  private var latest: (Key, Date, CalendarIndex)?
  private var loading: [Key: Task<CalendarIndex, Error>] = [:]

  func load(_ key: Key, month: DisplayMonth, connection: Connection?, force: Bool) async throws
    -> CalendarIndex
  {
    guard let connection else {
      latest = nil
      throw Failure("Connect a server in Settings for plans and logged sets.")
    }
    if !force, let (request, time, result) = latest, key == request, -time.timeIntervalSinceNow < 60
    {
      return result
    }
    if let task = loading[key] { return try await task.value }
    let task = Task {
      // The service filters by provider date. A time zone conversion can cross the month edge.
      let start = month.calendar.date(byAdding: .day, value: -2, to: month.start) ?? month.start
      let end = month.calendar.date(byAdding: .day, value: 2, to: month.end) ?? month.end
      let rows: [CalendarRecord] = try await connection.fetch(
        "calendar", params: ["start": start.dayID, "end": end.dayID])
      var index = CalendarIndex()
      try index.populate(rows, month: month)
      return index
    }
    loading[key] = task
    defer { loading[key] = nil }
    latest = nil
    let result = try await task.value
    latest = (key, .now, result)
    return result
  }
}

struct HealthIndex: Sendable {
  struct Workout: Identifiable, Sendable {
    let id: UUID
    let title: String
    let start: Date
    let duration: TimeInterval
    let km: Double?
  }
  struct Total: Sendable {
    var count = 0
    var seconds: TimeInterval = 0
    var km = 0.0
  }
  var workouts: [Date: [Workout]] = [:]
  var activities: [String: Total] = [:]
  var nights: [Date: Int] = [:]
}

actor DeviceHealth {
  static let shared = DeviceHealth()
  private let store = HKHealthStore()
  private let sleep = HKCategoryType(.sleepAnalysis)
  private var authorization: Task<Void, Error>?

  func read(_ month: DisplayMonth) async throws -> HealthIndex {
    guard HKHealthStore.isHealthDataAvailable() else {
      throw Failure("Health access needs a compatible device.")
    }
    if authorization == nil {
      authorization = Task {
        try await store.requestAuthorization(
          toShare: [], read: [HKObjectType.workoutType(), sleep])
      }
    }
    do { try await authorization?.value } catch {
      authorization = nil
      throw error
    }
    try Task.checkCancellation()
    var result = HealthIndex()
    let cal = month.calendar
    let range = HKQuery.predicateForSamples(
      withStart: month.start, end: month.end, options: .strictStartDate)
    let workouts = try await HKSampleQueryDescriptor(
      predicates: [.workout(range)], sortDescriptors: [SortDescriptor(\.startDate)]
    ).result(for: store)
    for w in workouts {
      let title: String =
        switch w.workoutActivityType {
        case .running: "Running"
        case .walking: "Walking"
        case .hiking: "Hiking"
        case .functionalStrengthTraining, .traditionalStrengthTraining: "Strength"
        case .yoga: "Yoga"
        case .swimming: "Swimming"
        case .cycling: "Cycling"
        case .rowing: "Rowing"
        case .highIntensityIntervalTraining: "Intervals"
        default: "Other workouts"
        }
      let day = cal.startOfDay(for: w.startDate)
      guard day >= month.start, day < month.end else { continue }
      let km = w.totalDistance?.doubleValue(for: .meterUnit(with: .kilo))
      result.workouts[day, default: []].append(
        .init(id: w.uuid, title: title, start: w.startDate, duration: w.duration, km: km))
      result.activities[title, default: .init()].count += 1
      result.activities[title, default: .init()].seconds += w.duration
      result.activities[title, default: .init()].km += km ?? 0
    }
    try Task.checkCancellation()
    let earliest = cal.date(byAdding: .day, value: -1, to: month.start)
    let sleepRange = HKQuery.predicateForSamples(withStart: earliest, end: month.end)
    let samples = try await HKSampleQueryDescriptor(
      predicates: [.categorySample(type: sleep, predicate: sleepRange)],
      sortDescriptors: [SortDescriptor(\.startDate)]
    ).result(for: store)
    let asleep = Set(
      [HKCategoryValueSleepAnalysis.asleepUnspecified, .asleepREM, .asleepCore, .asleepDeep].map(
        \.rawValue))
    var intervals: [DateInterval] = []
    for sample in samples where asleep.contains(sample.value) {
      if let last = intervals.last, sample.startDate <= last.end {
        intervals[intervals.count - 1] = DateInterval(
          start: last.start, end: max(last.end, sample.endDate))
      } else {
        intervals.append(DateInterval(start: sample.startDate, end: sample.endDate))
      }
    }
    var nights: [Date: TimeInterval] = [:]
    for interval in intervals {
      let today = cal.startOfDay(for: interval.end)
      let tomorrow = cal.date(byAdding: .day, value: 1, to: today) ?? today
      let day = cal.component(.hour, from: interval.end) >= 18 ? tomorrow : today
      if day >= month.start, day < month.end { nights[day, default: 0] += interval.duration }
    }
    result.nights = nights.mapValues { Int(($0 / 60).rounded()) }
    return result
  }
}
