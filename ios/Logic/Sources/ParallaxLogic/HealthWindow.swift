import Foundation

public enum HealthSpan: Int, CaseIterable, Sendable {
  case week = 7
  case month = 28
  case quarter = 90
  case year = 365
  public var title: String {
    switch self {
    case .week: "Week"
    case .month: "Month"
    case .quarter: "Quarter"
    case .year: "Year"
    }
  }
}

public struct HealthWindow: Sendable, Equatable {
  public let calendar: Calendar
  public let span: HealthSpan
  public let start, end: Date
  public let days: [Date]
  public init(
    _ span: HealthSpan, containing date: Date, calendar: Calendar = Calendar(identifier: .gregorian)
  ) {
    var cal = calendar
    cal.firstWeekday = 2
    self.calendar = cal
    self.span = span
    let first: Date
    let last: Date
    if span == .quarter {
      let month = cal.dateInterval(of: .month, for: date)!.start
      let offset = (cal.component(.month, from: date) - 1) % 3
      first = cal.date(byAdding: .month, value: -offset, to: month)!
      last = cal.date(byAdding: .month, value: 3, to: first)!
    } else {
      let unit: Calendar.Component = span == .week ? .weekOfYear : span == .year ? .year : .month
      let period = cal.dateInterval(of: unit, for: date)!
      first = period.start
      last = period.end
    }
    start = first
    end = last
    let count = cal.dateComponents([.day], from: first, to: last).day!
    days = (0..<count).map { cal.date(byAdding: .day, value: $0, to: first)! }
  }

  public func shifting(_ day: Date, by step: Int, today: Date) -> Date {
    let unit: Calendar.Component = span == .week ? .weekOfYear : span == .year ? .year : .month
    let moved = calendar.date(byAdding: unit, value: step * (span == .quarter ? 3 : 1), to: day)!
    return calendar.startOfDay(for: min(moved, today))
  }

  // Fixed-length lookups such as the upcoming agenda are independent of Health's calendar.
  public init(
    _ span: HealthSpan, through: Date, calendar: Calendar = Calendar(identifier: .gregorian)
  ) {
    self.calendar = calendar
    self.span = span
    let last = calendar.startOfDay(for: through)
    start = calendar.date(byAdding: .day, value: 1 - span.rawValue, to: last)!
    end = calendar.date(byAdding: .day, value: 1, to: last)!
    days = (1 - span.rawValue...0).map { calendar.date(byAdding: .day, value: $0, to: last)! }
  }
}

public struct SleepPart: Sendable, Equatable {
  public enum Stage: Int, Sendable { case unspecified, core, deep, rem, awake }
  public let stage: Stage
  public let start, end: Date
  public init(_ stage: Stage, _ start: Date, _ end: Date) {
    self.stage = stage
    self.start = start
    self.end = end
  }

  // Resolve overlapping sources before assigning any time to a wake date.
  // A staged reading wins over a generic interval, and awake wins over asleep.
  public static func nights(_ input: [SleepPart], calendar: Calendar) -> [Date: [SleepPart]] {
    var resolved: [SleepPart] = []
    var active: [SleepPart] = []
    let parts = input.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
    var index = 0
    for at in Set(parts.flatMap { [$0.start, $0.end] }).sorted() {
      active.removeAll { $0.end <= at }
      while index < parts.count && parts[index].start <= at {
        active.append(parts[index])
        index += 1
      }
      guard let stage = active.map(\.stage).max(by: { $0.rawValue < $1.rawValue }),
        let stop = active.map(\.end).min()
      else { continue }
      let next = index < parts.count ? min(stop, parts[index].start) : stop
      resolved.append(SleepPart(stage, at, next))
    }
    var nights: [Date: [SleepPart]] = [:]
    for session in SleepSession.group(resolved) {
      let wake = calendar.startOfDay(for: session.end)
      nights[wake, default: []].append(contentsOf: session.parts)
    }
    return nights
  }
}

public struct SleepSession: Identifiable, Sendable {
  public var id: Date { start }
  public let start, end: Date
  public let parts: [SleepPart]
  public let seconds: TimeInterval

  // Input is chronological and disjoint. A full hour without sleep starts a
  // new session. Shorter gaps and awake stages stay inside the window only.
  fileprivate static func group(_ parts: [SleepPart]) -> [Self] {
    var sessions: [Self] = []
    var first: Int?
    var last = 0
    var seconds: TimeInterval = 0
    func finish() {
      guard let first else { return }
      sessions.append(Self(
        start: parts[first].start, end: parts[last].end,
        parts: Array(parts[first...last]), seconds: seconds))
    }
    for i in parts.indices where parts[i].stage != .awake {
      if first != nil && parts[i].start.timeIntervalSince(parts[last].end) >= 3600 {
        finish()
        first = nil
        seconds = 0
      }
      if first == nil { first = i }
      last = i
      seconds += parts[i].end.timeIntervalSince(parts[i].start)
    }
    finish()
    return sessions
  }
}

// Round each stage once per wake date. Keep the exact timestamps and durations
// for charts and averages, but let the numbers a person can see add up.
public struct SleepBreakdown: Sendable {
  public let stageSeconds: [SleepPart.Stage: TimeInterval]
  public let sessionMinutes: [Int]
  public var minutes: Int { sessionMinutes.reduce(0, +) }

  public init(_ sessions: [SleepSession]) {
    var stages: [SleepPart.Stage: [TimeInterval]] = [:]
    for (i, session) in sessions.enumerated() {
      for part in session.parts {
        stages[part.stage, default: Array(repeating: 0, count: sessions.count)][i] +=
          part.end.timeIntervalSince(part.start)
      }
    }
    stageSeconds = stages.mapValues { $0.reduce(0, +) }
    var minutes = Array(repeating: 0, count: sessions.count)
    for (stage, seconds) in stages where stage != .awake {
      let whole = seconds.map { Int($0 / 60) }
      for i in minutes.indices { minutes[i] += whole[i] }
      // Give leftover minutes to the largest fractions of this stage.
      let leftover = Int((seconds.reduce(0, +) / 60).rounded()) - whole.reduce(0, +)
      let fractions = seconds.map { $0.truncatingRemainder(dividingBy: 60) }
      for i in minutes.indices.sorted(by: { fractions[$0] > fractions[$1] }).prefix(leftover) {
        minutes[i] += 1
      }
    }
    sessionMinutes = minutes
  }
}

public struct HeartZone: Identifiable, Equatable, Sendable {
  public let id: Int
  public let seconds: Double
  public init(index: Int, seconds: Double) {
    id = index + 1
    self.seconds = seconds
  }
}

public struct Movement: Sendable, Identifiable {
  public let id: UUID
  public let name: String
  public let start: Date?
  public let seconds: Double
  public let km: Double?
  public let logID: String?
  public let zones: [HeartZone]
  public let averageBPM: Double?
  public let activities: [String]
  public var zoneSeconds: Double { zones.reduce(0) { $0 + $1.seconds } }
  public var unclassified: Double { max(0, seconds - zoneSeconds) }
  public init(
    id: UUID = UUID(), name: String, start: Date?, seconds: Double, km: Double? = nil,
    logID: String? = nil, zones: [HeartZone] = [], averageBPM: Double? = nil,
    activities: [String] = []
  ) {
    self.id = id
    self.name = name
    self.start = start
    self.seconds = seconds
    self.km = km
    self.logID = logID?.lowercased()
    self.zones = zones.sorted { $0.id < $1.id }
    self.averageBPM = averageBPM
    self.activities = activities.isEmpty ? [name] : activities
  }
}

public struct HealthDay: Sendable, Identifiable {
  public let id: Date
  public var sleep: [SleepPart] = []
  public var sleepSessions: [SleepSession] { SleepSession.group(sleep) }
  public var countMissing = false
  public private(set) var meditations: [DateInterval] = []
  public var mindfulSeconds: TimeInterval { meditations.reduce(0) { $0 + $1.duration } }

  // Keep a session on the day it started. Multiple sources can record the same time.
  public mutating func setMeditations(_ sessions: [DateInterval]) {
    meditations = []
    for session in sessions.sorted(by: { $0.start < $1.start }) where session.duration > 0 {
      if let last = meditations.last, session.start < last.end {
        meditations[meditations.count - 1].end = max(last.end, session.end)
      } else {
        meditations.append(session)
      }
    }
  }
  public var moves: [Movement] = []
  public var steps, km, pulse, cardio: Double?
  public init(_ date: Date) { id = date }
  public var slept: Double? {
    let total = sleep.lazy.filter { $0.stage != .awake }.reduce(0) {
      $0 + $1.end.timeIntervalSince($1.start)
    }
    return total > 0 || countMissing ? total : nil
  }
  public mutating func includeLog(id: String, seconds: Double, linked: Set<String>) {
    guard !linked.contains(id.lowercased()) else { return }
    moves.append(
      Movement(
        id: UUID(uuidString: id) ?? UUID(), name: "Strength", start: nil,
        seconds: seconds, logID: id))
  }
  public enum Activity: Identifiable, Sendable {
    case workout(Movement)
    case meditation(DateInterval)

    public var id: String {
      switch self {
      case .workout(let move): move.id.uuidString
      case .meditation(let session): "mindful-\(session.start.timeIntervalSinceReferenceDate)"
      }
    }
    public var start: Date? {
      switch self {
      case .workout(let move): move.start
      case .meditation(let session): session.start
      }
    }
    public var seconds: Double {
      switch self {
      case .workout(let move): move.seconds
      case .meditation(let session): session.duration
      }
    }
    public var isMeditation: Bool {
      if case .meditation = self { return true }
      return false
    }
  }

  public var activities: [Activity] {
    (training.map(Activity.workout) + meditations.map(Activity.meditation))
      .sorted { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
  }

  public struct TimelineBlock: Identifiable, Sendable {
    public var id: String { activity.id }
    public let activity: Activity
    public let hour: Double
    public var endHour: Double { min(30, hour + activity.seconds / 3600) }
    public var midpoint: Double { (hour + endHour) / 2 }
  }

  public var timelineBlocks: [TimelineBlock] {
    activities.compactMap { event in
      event.start.map { TimelineBlock(activity: event, hour: clockHour($0)) }
    }.sorted { $0.midpoint < $1.midpoint }
  }

  // Keep one row. Give back-to-back sessions a little room on either side of their
  // midpoint without shifting the time bands or moving unrelated symbols.
  public static func timelineCenters(_ blocks: [TimelineBlock], width: Double) -> [Double] {
    let x = blocks.map { width * $0.midpoint / 30 }
    func nudge(_ gap: Double) -> Double { min(5, max(0, (15 - gap) / 2)) }
    return x.indices.map { i in
      let left = i > 0 ? nudge(x[i] - x[i - 1]) : 0
      let right = i + 1 < x.count ? nudge(x[i + 1] - x[i]) : 0
      return min(width, max(0, x[i] + left - right))
    }
  }

  public var training: [Movement] { moves.filter { $0.name != "Walking" } }
  public var seconds: Double { training.reduce(0) { $0 + $1.seconds } }
}

extension Array where Element == HealthDay {
  public var mindfulDays: Int { count { !$0.meditations.isEmpty } }
  public var mindfulSeconds: TimeInterval { reduce(0) { $0 + $1.mindfulSeconds } }

  public func mean(_ key: KeyPath<HealthDay, Double?>) -> Double? {
    let values = compactMap { $0[keyPath: key] }
    return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
  }
  // No extrapolation across a window with no sleep records. Today's empty
  // night is provisional until noon, so opening Bok at 2 am won't add a zero.
  public mutating func resolveNights(
    _ nights: [Date: [SleepPart]], calendar: Calendar, now: Date,
    earliest: Date? = nil
  ) {
    let history = contains { day in nights[day.id]?.contains { $0.stage != .awake } == true }
    for index in indices {
      let date = self[index].id
      self[index].sleep = nights[date] ?? []
      let prior = calendar.date(byAdding: .day, value: -1, to: date)!
      self[index].countMissing =
        history && prior >= (earliest ?? .distantPast)
        && calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date)! <= now
    }
  }
}

public func overlapMinutes(_ a: DateInterval, _ b: DateInterval, on day: DateInterval) -> Int {
  let start = max(a.start, b.start, day.start)
  let end = min(a.end, b.end, day.end)
  return max(0, Int(ceil(end.timeIntervalSince(start) / 60)))
}

// Group backwards from the last day so the most recent week is always seven days.
// Preserve partial calendar months at both ends of a rolling year.
public struct HealthPeriod: Identifiable, Sendable {
  public let days: [HealthDay]
  public var id: Date { days[0].id }
  public var dates: ClosedRange<Date> { id...days[days.count - 1].id }
  public var sleep: Double? { days.mean(\.slept) }
  public var trained: Int { days.filter { !$0.training.isEmpty }.count }

  // Only compare equal spans with complete denominators, expressed in whole minutes.
  public static func change(_ days: [HealthDay], length: Int) -> Int? {
    guard length > 0, length <= days.count / 2 else { return nil }
    let times = days.suffix(length * 2).compactMap(\.slept)
    guard times.count == length * 2 else { return nil }
    let difference = times.suffix(length).reduce(0, +) - times.prefix(length).reduce(0, +)
    return Int((difference / Double(length) / 60).rounded())
  }

  public static func groups(
    _ days: [HealthDay], monthly: Bool, calendar: Calendar = Calendar(identifier: .gregorian)
  ) -> [Self] {
    var result: [Self] = []
    var end = days.count
    while end > 0 {
      var start = end - 1
      if monthly {
        while start > 0
          && calendar.isDate(days[start - 1].id, equalTo: days[end - 1].id, toGranularity: .month)
        {
          start -= 1
        }
      } else {
        start = max(0, end - 7)
      }
      result.append(Self(days: Array(days[start..<end])))
      end = start
    }
    return result.reversed()
  }
}

extension HealthDay {
  // Local clock position from 18:00 on the previous day, independent of elapsed duration.
  public func clockHour(_ date: Date, calendar: Calendar = Calendar(identifier: .gregorian))
    -> Double
  {
    let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
    let day = calendar.dateComponents([.day], from: id, to: calendar.startOfDay(for: date)).day ?? 0
    let hour = day * 24 + (parts.hour ?? 0) + 6
    return Double(hour) + Double(parts.minute ?? 0) / 60 + Double(parts.second ?? 0) / 3600
  }
}
