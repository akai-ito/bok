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
