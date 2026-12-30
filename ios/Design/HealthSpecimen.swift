import ParallaxLogic
import SwiftUI

struct HealthSpecimen: View {
  private static let reference = Calendar(identifier: .gregorian).date(
    from: DateComponents(year: 2031, month: 8, day: 28))!
  @State private var date = reference
  @State private var showSteps = false
  @State private var span = HealthSpan.month
  @State private var selected: HealthRoute?
  @State private var offline = false
  @State private var values: [String: Int] = [:]
  private static let sample: [HealthDay] = {
    let window = HealthWindow(.year, through: reference)
    return window.days.enumerated().map { i, date in
      var day = HealthDay(date)
      day.pulse = 52 + sin(Double(i) * 0.6) * 4 + Double(i * 17 % 3)
      if i % 3 != 1 { day.cardio = 43.6 + sin(Double(i) * 0.37) + Double(i % 28) / 10 }
      day.steps = Double(i == 18 ? 20430 : 1500 + i * 4313 % 13400)
      let start = date.addingTimeInterval(
        Double(i == 359 ? 0 : i > 357 ? i * 4177 % 29000 : i * 773 % 7500))
      day.countMissing = true
      if i % 13 != 0 {
        var clock = start
        for stage in [
          SleepPart.Stage.core, .deep, .core, .rem, .core, .awake, .rem, .core, .deep, .core, .rem,
        ] {
          let end = clock.addingTimeInterval(
            stage == .awake ? 400 : Double((i > 357 ? 900 : 1800) + i * 499 % 1050))
          day.sleep.append(SleepPart(stage, clock, end))
          clock = end
        }
      }
      if i % (i > 340 ? 4 : 2) == 0 {
        day.moves = [
          Movement(
            name: i % 3 == 1 ? "Running" : "Strength",
            start: date.addingTimeInterval(39600 + Double(i * 2511 % 28500)),
            seconds: Double(1200 + i * 411 % 2380))
        ]
      }
      if i == 363 {
        func at(_ m: Int) -> Date { date.addingTimeInterval(Double(m * 60)) }
        let parts = [
          SleepPart(.core, at(-30), at(60)), .init(.deep, at(60), at(115)),
          .init(.awake, at(115), at(130)), .init(.rem, at(130), at(180)),
          .init(.core, at(180), at(300)), .init(.rem, at(300), at(345)),
          .init(.core, at(1030), at(1095)), .init(.rem, at(1095), at(1120)),
        ]
        day.sleep = SleepPart.nights(parts, calendar: window.calendar)[date] ?? []
      }
      if i == 364 {
        day.moves = [
          Movement(
            name: "Running", start: date.addingTimeInterval(7 * 3600), seconds: 1800, km: 4.7),
          Movement(
            name: "Strength", start: date.addingTimeInterval(7.5 * 3600), seconds: 1200,
            zones: [HeartZone(index: 0, seconds: 720), HeartZone(index: 1, seconds: 410)],
            averageBPM: 108),
        ]
      }
      if i >= 351 && (i < 358 || i % 3 != 0) {
        let minute = [358: 530, 359: 780, 361: 1120, 362: 570][i] ?? 780
        var sessions = [
          DateInterval(start: date.addingTimeInterval(Double(minute * 60)), duration: 600)
        ]
        if i == 364 {
          sessions.append(DateInterval(start: date.addingTimeInterval(18 * 3600), duration: 300))
        }
        day.setMeditations(sessions)
      }
      return day
    }
  }()
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      let window = HealthWindow(span, containing: date)
      let days = Self.sample.filter { $0.id >= window.start && $0.id < window.end }
      Picker("Display", selection: $span) {
        ForEach(HealthSpan.allCases, id: \.self) { Text($0.title).tag($0) }
      }.pickerStyle(.segmented)
      Text(window.label).font(TypeStyle.title)
      if offline {
        HealthWarning(message: "Bok set log unavailable. Showing Apple Health only.") {
          offline = false
        }
      }
      HealthChart(
        window: window, days: days, selected: $date, showSteps: showSteps, open: { selected = $0 },
        month: {
          date = $0
          span = .month
        }
      )
      .sheet(item: $selected) { route in
        HealthDetails(
          first: route, days: days, window: window, useHealth: true, retry: { offline = false },
          message: ""
        ) { _ in EmptyView() }
      }
      Button("Simulate timeout") { offline = true }
      Toggle("Show steps on chart", isOn: $showSteps).tint(Ink.Data.running)
      Divider()
      Text("Resting heart rate").font(TypeStyle.title)
      HealthTrendChart(days: days, field: \.pulse, unit: "bpm", color: Ink.Data.pulse)
      Divider()
      Text("VO₂ max").font(TypeStyle.title)
      HealthTrendChart(
        days: days, field: \.cardio, unit: "mL/kg/min", color: Ink.Data.running)
      Divider()
      Text("Bodyweight").font(TypeStyle.title)
      SetGrid(
        exercises: ["Push-ups", "Squats", "Single-leg calf raises"], rounds: 5,
        value: { n, i in
          let key = n + String(i)
          return values[key].map { String($0) } ?? (i == 1 ? "12" : nil)
        }, select: { n, i in values[n + String(i), default: i == 1 ? 12 : 0] += 1 })
      Text("Plans").font(TypeStyle.title)
      AgendaLine(
        title: "Printmaking at the community studio", time: "15:00 – 15:45", location: "Workshop",
        tentative: true, overlap: 15, current: false)
    }
  }
}
