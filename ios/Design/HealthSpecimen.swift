import ParallaxLogic
import SwiftUI

struct HealthSpecimen: View {
  @State private var date: Date?
  @State private var meditation = false
  @State private var showSteps = false
  @State private var span = HealthSpan.month
  @State private var focus: ClosedRange<Date>?
  @State private var selected: String?
  @State private var values: [String: Int] = [:]
  private static let sample: [HealthDay] = {
    let window = HealthWindow(.year, through: .now)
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
      if i == 359 {
        day.moves = [
          Movement(
            name: "Running", start: date.addingTimeInterval(7 * 3600), seconds: 1800, km: 4.7),
          Movement(name: "Strength", start: date.addingTimeInterval(7.5 * 3600), seconds: 1200),
          Movement(name: "Yoga", start: date.addingTimeInterval(21 * 3600), seconds: 900),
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
      let range = Array(Self.sample.suffix(span.rawValue))
      let days = range.filter { focus?.contains($0.id) ?? true }
      Picker("Display", selection: $span) {
        ForEach(HealthSpan.allCases, id: \.self) { Text($0.title).tag($0) }
      }.pickerStyle(.segmented)
        .onChange(of: span) {
          date = nil
          focus = nil
        }
      if focus != nil {
        Button(span == .year ? "All months" : "All weeks") {
          focus = nil
          date = nil
        }
      }
      if let date { Button(date.formatted(date: .complete, time: .omitted)) { self.date = nil } }
      HealthChart(
        days: days, selection: $date,
        showSteps: showSteps,
        onSleep: { selected = "Sleep" }, onTraining: { selected = "Training" },
        onMeditation: { meditation = true },
        openPeriod: { focus = $0 }
      )
      .sheet(isPresented: $meditation) {
        NavigationStack {
          ScrollView {
            MeditationHistory(days: days.filter { date == nil || date == $0.id }).padding(
              Measure.gutter)
          }.navigationTitle("Meditation").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { meditation = false } }
        }
      }
      Toggle("Show steps on chart", isOn: $showSteps).tint(Ink.Data.running)
      Divider()
      Text("Resting heart rate").font(TypeStyle.title)
      HealthTrendChart(days: days, field: \.pulse, unit: "bpm", color: Ink.Data.pulse)
      Divider()
      Text("VO₂ max").font(TypeStyle.title)
      HealthTrendChart(
        days: days, field: \.cardio, unit: "mL/kg/min", color: Ink.Data.running)
      if let selected { Text(selected) }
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
