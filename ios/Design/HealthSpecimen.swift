import ParallaxLogic
import SwiftUI

struct HealthSpecimen: View {
  @State private var date: Date?
  @State private var showSteps = true
  @State private var week = false
  @State private var selected: String?
  @State private var values: [String: Int] = [:]
  private static let sample: [HealthDay] = {
    let window = HealthWindow(.month, through: .now)
    return window.days.enumerated().map { i, date in
      var day = HealthDay(date)
      day.pulse = 52 + sin(Double(i) * 0.6) * 4 + Double(i * 17 % 3)
      if i % 3 != 1 { day.cardio = 43.6 + sin(Double(i) * 0.37) + Double(i) / 10 }
      day.steps = Double(i == 18 ? 20430 : 1500 + i * 4313 % 13400)
      let start = date.addingTimeInterval(Double(i * 773 % 7500))
      day.countMissing = true
      if i != 11 {
        var clock = start
        for stage in [
          SleepPart.Stage.core, .deep, .core, .rem, .core, .awake, .rem, .core, .deep, .core, .rem,
        ] {
          let end = clock.addingTimeInterval(stage == .awake ? 400 : Double(1700 + i * 499 % 1400))
          day.sleep.append(SleepPart(stage, clock, end))
          clock = end
        }
      }
      if i % 3 != 0 {
        day.moves = [
          Movement(
            name: i % 4 == 1 ? "Running" : "Strength",
            start: date.addingTimeInterval(39600 + Double(i * 2511 % 28500)),
            seconds: Double(1200 + i * 411 % 2380))
        ]
      }
      return day
    }
  }()
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Picker("Display", selection: $week) {
        Text("4 weeks").tag(false)
        Text("7 days").tag(true)
      }.pickerStyle(.segmented)
        .onChange(of: week) { date = nil }
      if let date { Button(date.formatted(date: .complete, time: .omitted)) { self.date = nil } }
      HealthChart(
        days: week ? Array(Self.sample.suffix(7)) : Self.sample, selection: $date,
        showSteps: showSteps,
        onSleep: { selected = "Sleep" }, onTraining: { selected = "Training" })
      Toggle("Show steps on chart", isOn: $showSteps)
      Divider()
      Text("Resting heart rate").font(TypeStyle.title)
      HealthTrendChart(days: Self.sample, field: \.pulse, unit: "bpm", color: Ink.Data.pulse)
      Divider()
      Text("VO₂ max").font(TypeStyle.title)
      HealthTrendChart(
        days: Self.sample, field: \.cardio, unit: "mL/kg/min", color: Ink.Data.running)
      if let selected { Text(selected) }
      Divider()
      Text("Bodyweight").font(TypeStyle.title)
      SetGrid(
        exercises: ["Push-ups", "Squats", "Single-leg calf raises"], rounds: 2,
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
