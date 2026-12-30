import Foundation
import ParallaxLogic
import Testing

struct HealthWindowTests {
  let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/London")!
    return c
  }()
  var last: Date { cal.date(from: DateComponents(year: 2026, month: 4, day: 12))! }

  @Test func sleepDurationExcludesAwakeTimeAndGaps() {
    var day = HealthDay(last)
    func at(_ minutes: Double) -> Date { last.addingTimeInterval(minutes * 60) }
    day.sleep = [
      .init(.deep, at(-10), at(0)), .init(.core, at(0), at(35)),
      .init(.awake, at(35), at(46)), .init(.rem, at(46), at(64)),
      .init(.unspecified, at(120), at(145)),
    ]
    let expected: TimeInterval = (10 + 35 + 18 + 25) * 60
    #expect(day.slept == expected)
    day.sleep = []
    #expect(day.slept == nil)
  }

  @Test func meditationCountsDaysAndDeduplicatesOverlapsWithoutAddingTraining() {
    var days = HealthWindow(.week, through: last, calendar: cal).days.map(HealthDay.init)
    #expect(days.mindfulDays == 0)
    let start = days[2].id.addingTimeInterval(3600 * 8)
    let morning = DateInterval(start: start, duration: 600)
    let overlapping = DateInterval(start: start.addingTimeInterval(300), duration: 600)
    let evening = DateInterval(start: start.addingTimeInterval(36000), duration: 300)
    days[2].setMeditations([
      evening, overlapping, morning, morning, DateInterval(start: start, duration: 0),
    ])
    #expect(days.mindfulDays == 1)
    #expect(days[2].meditations == [DateInterval(start: start, duration: 900), evening])
    #expect(days.mindfulSeconds == 1200)
    #expect(days[2].seconds == 0)
    days[5].setMeditations([
      DateInterval(start: days[5].id.addingTimeInterval(86200), duration: 600)
    ])
    #expect(days.mindfulDays == 2)
    #expect(days.mindfulSeconds == 1800)
    #expect(HealthPeriod.groups(days, monthly: false).first?.trained == 0)
  }

  @Test func timelineKeepsBothWorkoutsAboveTheirOwnTimeBands() {
    let calendar = Calendar(identifier: .gregorian)
    let date = calendar.startOfDay(for: last)
    var day = HealthDay(date)
    func session(_ hour: Int, _ minute: Int, name: String = "Running") -> Movement {
      Movement(
        name: name, start: calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date),
        seconds: 1200)
    }
    day.moves = [
      session(21, 0), session(8, 30), session(9, 0, name: "Strength"),
      session(13, 0, name: "Walking"),
      Movement(name: "Strength", start: nil, seconds: 900),
    ]
    let blocks = day.timelineBlocks
    #expect(blocks.count == 3)
    #expect(abs(blocks[0].endHour - blocks[0].hour - 1.0 / 3) < 0.0001)
    #expect(blocks.map(\.hour) == [14.5, 15, 27])
    let centers = HealthDay.timelineCenters(blocks, width: 300)
    #expect(centers[1] - centers[0] == 15)
    let midpoint = (blocks[0].midpoint + blocks[1].midpoint) * 5
    #expect(abs((centers[0] + centers[1]) / 2 - midpoint) < 0.0001)
    #expect(centers[2] == 300 * blocks[2].midpoint / 30)
    #expect(HealthDay.timelineCenters(blocks, width: 960) == blocks.map { 960 * $0.midpoint / 30 })
    #expect(day.training.count == 4)
    #expect(day.seconds == 4500)
  }

  @Test func meditationSharesTheClockButNeverDisplacesAWorkout() {
    let date = Calendar.current.startOfDay(for: last)
    var day = HealthDay(date)
    let morning = date.addingTimeInterval(8 * 3600)
    day.moves = [Movement(name: "Running", start: morning, seconds: 1800)]
    day.setMeditations([
      DateInterval(start: morning.addingTimeInterval(1800), duration: 600),
      DateInterval(start: morning.addingTimeInterval(2700), duration: 300),
      DateInterval(start: date.addingTimeInterval(86340), duration: 600),
    ])
    let blocks = day.timelineBlocks
    #expect(blocks.map(\.activity.isMeditation) == [false, true, true, true])
    #expect(blocks[1].hour == 14.5)
    #expect(abs(blocks[1].endHour - 14.5 - 1.0 / 6) < 0.0001)
    #expect(blocks.last?.endHour == 30)
    let centers = HealthDay.timelineCenters(blocks, width: 300)
    #expect(centers.count == 4 && centers == centers.sorted())
    #expect(centers.last == 300 * blocks[3].midpoint / 30)
    #expect(day.seconds == 1800)
    #expect(day.mindfulSeconds == 1500)
    day.moves = []
    #expect(HealthDay.timelineCenters(day.timelineBlocks, width: 300).count == 3)
  }

  @Test func localDaysSurviveDaylightSaving() {
    let window = HealthWindow(.month, through: last, calendar: cal)
    #expect(window.days.count == 28)
    #expect(window.days.allSatisfy { cal.component(.hour, from: $0) == 0 })
    #expect(window.end.timeIntervalSince(window.start) == 28 * 86400 - 3600)
    #expect(HealthWindow(.year, through: last, calendar: cal).days.count == 365)
  }
  @Test func missedNightAndLateSync() {
    let window = HealthWindow(.month, through: last, calendar: cal)
    var records = Dictionary(
      uniqueKeysWithValues: window.days.map {
        ($0, [SleepPart(.core, $0, $0.addingTimeInterval(25200))])
      })
    var days = window.days.map(HealthDay.init)
    days.resolveNights([:], calendar: cal, now: window.end)
    #expect(days.mean(\.slept) == nil)
    records[last] = nil
    records[window.start] = nil
    days.resolveNights(records, calendar: cal, now: last)
    #expect(days.last?.slept == nil)
    days.resolveNights(records, calendar: cal, now: window.end)
    #expect(days.mean(\.slept) == 23400)
    records[last] = [SleepPart(.unspecified, last, last.addingTimeInterval(7200))]
    days.resolveNights(records, calendar: cal, now: window.end)
    #expect(days.last?.slept == 7200)
  }
  @Test func eveningNapBelongsWithTheEarlierSleepAndNotTheNextNight() {
    func at(_ minute: Int) -> Date { last.addingTimeInterval(Double(minute * 60)) }
    let nights = SleepPart.nights([
      .init(.rem, at(1100), at(1160)), .init(.core, at(-90), at(270)),
      .init(.unspecified, at(990), at(1160)), .init(.awake, at(1090), at(1100)),
      .init(.core, at(990), at(1090)), .init(.deep, at(1390), at(1440)),
      .init(.core, at(1440), at(1800)),
    ], calendar: cal)
    var days = [HealthDay(last), HealthDay(at(1440)), HealthDay(at(2880))]
    days.resolveNights(nights, calendar: cal, now: at(3700))
    #expect(days.map(\.slept) == [520 * 60, 410 * 60, 0])
    let sessions = days[0].sleepSessions
    #expect(sessions.map(\.start) == [at(-90), at(990)])
    #expect(sessions.map(\.end) == [at(270), at(1160)])
    #expect(sessions.map(\.seconds) == [360 * 60, 160 * 60])
    #expect(sessions.last?.parts.map(\.stage) == [.core, .awake, .rem])
    #expect(days[1].sleepSessions.count == 1)
    #expect(days[2].sleepSessions.isEmpty)
  }

  @Test func displayedSleepAddsUpAcrossStagesAndSessionsButAveragesKeepSeconds() {
    func at(_ seconds: Double) -> Date { last.addingTimeInterval(seconds) }
    var day = HealthDay(last)
    day.sleep = [
      .init(.core, at(0), at(615)), .init(.awake, at(615), at(816)),
      .init(.rem, at(816), at(2052)), .init(.core, at(7000), at(7623)),
    ]
    let breakdown = SleepBreakdown(day.sleepSessions)
    #expect(breakdown.stageSeconds == [.core: 1238, .rem: 1236, .awake: 201])
    #expect(breakdown.minutes == 42)
    #expect(breakdown.sessionMinutes == [31, 11])
    #expect([day].mean(\.slept) == 2474)

    day.sleep = [
      .init(.unspecified, at(0), at(635)), .init(.unspecified, at(5000), at(5635)),
    ]
    let generic = SleepBreakdown(day.sleepSessions)
    #expect(generic.minutes == 21)
    #expect(generic.sessionMinutes == [11, 10])
    #expect(SleepBreakdown([]).sessionMinutes.isEmpty)
  }

  @Test func sleepBreaksDoNotCountAsSleepOrCreatePhantomSessions() {
    func at(_ minute: Int) -> Date { last.addingTimeInterval(Double(minute * 60)) }
    let nights = SleepPart.nights([
      .init(.awake, at(-60), at(-20)), .init(.core, at(-20), at(-5)),
      .init(.awake, at(-5), at(10)), .init(.rem, at(10), at(50)),
      .init(.deep, at(109), at(120)), .init(.awake, at(120), at(180)),
      .init(.unspecified, at(180), at(200)), .init(.awake, at(200), at(210)),
    ], calendar: cal)
    var day = HealthDay(last)
    day.sleep = nights[last] ?? []
    #expect(nights.count == 1)
    #expect(day.sleepSessions.map(\.seconds) == [66 * 60, 20 * 60])
    #expect(day.sleepSessions.map(\.end) == [at(120), at(200)])
    let expected: TimeInterval = 86 * 60
    #expect(day.slept == expected)
    #expect(SleepPart.nights([.init(.awake, at(0), at(20))], calendar: cal).isEmpty)
  }

  @Test func wakeDateAcrossYearAndDaylightSavingBoundaries() {
    for (month, day, hours) in [(1, 1, 8), (3, 29, 7), (10, 25, 9)] {
      let wake = cal.date(from: DateComponents(year: 2026, month: month, day: day))!
      let start = cal.date(byAdding: .hour, value: -1, to: wake)!
      let end = cal.date(bySettingHour: 7, minute: 0, second: 0, of: wake)!
      let nights = SleepPart.nights(
        [.init(.core, start, wake), .init(.deep, wake, end)], calendar: cal)
      var days = [HealthDay(cal.startOfDay(for: start)), HealthDay(wake)]
      days.resolveNights(nights, calendar: cal, now: end)
      #expect(days.map(\.slept) == [0, Double(hours * 3600)])
      #expect(days[1].sleepSessions.first?.start == start)
      #expect(days[1].sleepSessions.first?.end == end)
    }
  }

  @Test func stagesAndOverlappingSources() {
    let start = last.addingTimeInterval(-3600)
    let end = last.addingTimeInterval(7200)
    let bands = SleepPart.nights(
      [
        SleepPart(.unspecified, start, end), SleepPart(.deep, start, last),
        SleepPart(.awake, last, last.addingTimeInterval(300)),
      ], calendar: cal)
    var d = HealthDay(last)
    d.sleep = bands[last] ?? []
    #expect(d.slept == 10500)
    #expect(d.sleep.map(\.stage) == [.deep, .awake, .unspecified])
  }
  @Test func midnightAndBackToBackPlans() {
    let d = DateInterval(start: last, duration: 86400)
    let a = DateInterval(start: last.addingTimeInterval(-7200), duration: 8100)
    let b = DateInterval(start: last.addingTimeInterval(-3600), duration: 6000)
    #expect(overlapMinutes(a, b, on: d) == 15)
    #expect(overlapMinutes(a, DateInterval(start: a.end, duration: 800), on: d) == 0)
  }
  @Test func walkingDoesNotBecomeTraining() {
    var day = HealthDay(last)
    day.steps = 20430
    day.moves = [Movement(name: "Walking", start: last, seconds: 3000)]
    #expect(day.training.isEmpty)
    day.moves.append(Movement(name: "Running", start: last, seconds: 1200))
    #expect(day.seconds == 1200)
    #expect(day.steps == 20430)
  }
  @Test func linkedBokWorkoutIsCountedOnce() {
    var day = HealthDay(last)
    day.moves = [Movement(name: "Strength", start: last, seconds: 1600)]
    day.includeLog(id: "BOK-A", seconds: 1600, linked: ["bok-a"])
    #expect(day.seconds == 1600)
    day.includeLog(id: "BOK-B", seconds: 350, linked: ["bok-a"])
    #expect(day.seconds == 1950)
  }
}

extension HealthWindowTests {
  @Test func trendsKeepActualReadingsAndSkipEmptyIntervals() {
    var days = HealthWindow(.quarter, through: last, calendar: cal).days.map(HealthDay.init)
    #expect(HealthTrend(days, field: \.cardio).points.isEmpty)
    days[0].pulse = 60
    days[1].pulse = 70
    days[89].pulse = 50
    let trend = HealthTrend(days, field: \.pulse)
    #expect(trend.readings.map(\.value) == [60, 70, 50])
    #expect(trend.points.map(\.value) == [65, 50])
    #expect(trend.points.last?.end == days.last?.id)
    #expect(trend.average == 60)
    #expect(HealthTrend(Array(days.prefix(28)), field: \.pulse).points.map(\.value) == [60, 70])
    var year = HealthWindow(.year, through: last).days.map(HealthDay.init)
    year[0].cardio = 44
    year[364].cardio = 46
    #expect(HealthTrend(year, field: \.cardio).points.map(\.value) == [44, 46])
  }
}

extension HealthWindowTests {
  @Test func compareWeeksWithoutLosingDays() {
    var days = HealthWindow(.quarter, through: last, calendar: cal).days.map(HealthDay.init)
    days[89].countMissing = true
    days[88].sleep = [SleepPart(.core, days[88].id, days[88].id.addingTimeInterval(21600))]
    days[88].moves = [
      .init(name: "Running", start: nil, seconds: 1800),
      .init(name: "Strength", start: nil, seconds: 900),
    ]
    let weeks = HealthPeriod.groups(days, monthly: false, calendar: cal)
    #expect(weeks.count == 13)
    #expect(weeks.first?.days.count == 6)
    #expect(weeks.last?.days.count == 7)
    #expect(weeks.last?.sleep == 10800)
    #expect(weeks.first?.sleep == nil)
    #expect(weeks.last?.trained == 1)
    #expect(weeks.flatMap(\.days).map(\.id) == days.map(\.id))
    let year = HealthWindow(.year, through: last, calendar: cal).days.map(HealthDay.init)
    let months = HealthPeriod.groups(year, monthly: true, calendar: cal)
    #expect(months.count == 13)
    #expect(months.last?.days.count == 12)
    #expect(months.flatMap(\.days).map(\.id) == year.map(\.id))
  }

  @Test func changeRequiresComparableNights() {
    var days = HealthWindow(.month, through: last, calendar: cal).days.map(HealthDay.init)
    for i in days.indices {
      let start = days[i].id
      let length: Double = i < 21 ? 7 : 6
      days[i].sleep = [SleepPart(.core, start, start.addingTimeInterval(3600 * length))]
    }
    #expect(HealthPeriod.change(days, length: 7) == -60)
    #expect(HealthPeriod.change(days, length: 30) == nil)
    days[27].sleep = []
    #expect(HealthPeriod.change(days, length: 7) == nil)
    days[27].countMissing = true
    #expect(HealthPeriod.change(days, length: 7) == -111)
  }

  @Test func timelineUsesClockTimeAcrossMidnightAndDST() {
    let start = cal.date(from: DateComponents(year: 2026, month: 3, day: 29))!
    let day = HealthDay(start)
    #expect(day.clockHour(start.addingTimeInterval(-21600), calendar: cal) == 0)
    #expect(day.clockHour(start, calendar: cal) == 6)
    #expect(day.clockHour(start.addingTimeInterval(5 * 3600), calendar: cal) == 12)
    #expect(day.clockHour(start.addingTimeInterval(17 * 3600), calendar: cal) == 24)
  }

  @Test func calendarWeeksAndCompletePeriods() {
    func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
      cal.date(from: DateComponents(year: y, month: m, day: d))!
    }
    let today = date(2032, 1, 1)
    let week = HealthWindow(.week, containing: today, calendar: cal)
    #expect(week.start == date(2031, 12, 29))
    #expect(week.end == date(2032, 1, 5))
    #expect(week.days.filter { $0 <= today }.count == 4)
    #expect(week.shifting(week.start, by: 1, today: today) == today)
    let year = HealthWindow(.year, containing: today, calendar: cal)
    #expect(year.days.count == 366)
    #expect(year.end == date(2033, 1, 1))
    let quarter = HealthWindow(.quarter, containing: week.start, calendar: cal)
    #expect(quarter.start == date(2031, 10, 1))
    #expect(quarter.days.count == 92)
    #expect(quarter.end == today)
    #expect(quarter.shifting(quarter.start, by: -1, today: today) == date(2031, 7, 1))
    let march = HealthWindow(.month, containing: date(2032, 3, 31), calendar: cal)
    #expect(march.days.count == 31)
    #expect(march.end.timeIntervalSince(march.start) == 31 * 86400 - 3600)
    #expect(march.shifting(march.days.last!, by: -1, today: march.end) == date(2032, 2, 29))
    #expect(
      HealthTrend(quarter.days.map(HealthDay.init), field: \.pulse, span: .quarter).interval
        == "Weekly averages")
  }

  @Test func sleepBoundariesDoNotCreateZeroesOutsideAccess() {
    let week = HealthWindow(.week, containing: last, calendar: cal)
    var days = week.days.map(HealthDay.init)
    let d = week.days[3]
    let nights = [d: [SleepPart(.core, d, d.addingTimeInterval(3600))]]
    days.resolveNights(nights, calendar: cal, now: last, earliest: week.days[1])
    #expect(days.map(\.slept) == [nil, nil, 0, 3600, 0, 0, nil])
    days.resolveNights(
      nights, calendar: cal, now: last.addingTimeInterval(43200), earliest: week.days[1])
    #expect(days.last?.slept == 0)
  }

  @Test func distinctSessionsAndGroupedActivities() {
    var day = HealthDay(last)
    let zones = [HeartZone(index: 1, seconds: 100), HeartZone(index: 0, seconds: 365)]
    let move = Movement(
      name: "Running", start: last, seconds: 500, zones: zones, activities: ["Running", "Strength"])
    day.moves = [move]
    #expect(day.training.count == 1 && day.training.flatMap(\.activities).count == 2)
    #expect(move.zones.map(\.id) == [1, 2])
    #expect(move.unclassified == 35)
    let log = UUID()
    day.includeLog(id: log.uuidString, seconds: 900, linked: [])
    #expect(day.training.last?.id == log)
    #expect(day.training.count == 2 && day.seconds == 1400)
  }
}
