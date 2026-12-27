import Charts
import ParallaxLogic
import SwiftUI

struct HealthPage: View {
  @Environment(Session.self) private var model
  @Environment(\.scenePhase) private var phase
  @Environment(\.dynamicTypeSize) private var size
  @AppStorage("useHealth") private var enabled = false
  @AppStorage("training.inprogress") private var pending = Data()
  @State private var window = HealthWindow(.month, through: .now)
  @State private var selection: Date?
  @State private var days: [HealthDay] = []
  @State private var index = CalendarIndex()
  @State private var reading = false
  @State private var note = ""
  @State private var revision = 0
  @State private var panel: Panel?
  @State private var lastRead = Date.distantPast
  private enum Panel: String, Identifiable {
    case sleep = "Sleep"
    case logs = "Training"
    case heart = "Resting heart rate"
    case cardio = "VO₂ max"
    case add = "Add sleep"
    var id: String { rawValue }
  }
  private var selected: HealthDay? { days.first { $0.id == selection } }
  private var cal: Calendar { window.calendar }
  private var latest: Bool { window.end > Date() }
  private struct Key: Equatable {
    let window: HealthWindow
    let account: UUID
    let enabled: Bool
    let version, revision: Int
  }
  private var key: Key {
    .init(
      window: window, account: model.account, enabled: enabled, version: model.dailyRefresh,
      revision: revision)
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if !pending.isEmpty {
          Button {
            model.sheet = .workout
          } label: {
            HStack {
              Label("Resume training", systemImage: "dumbbell.fill")
              Spacer()
              Image(systemName: "chevron.right")
            }
            .padding(14).glass()
          }
        }
        Picker("Range", selection: Binding(get: { window.span }, set: { resize($0) })) {
          ForEach(HealthSpan.allCases, id: \.self) { span in Text(span.title).tag(span) }
        }.pickerStyle(.segmented)
        navigation
        if !enabled {
          Button("Use Apple Health") { enabled = true }.buttonStyle(.glassProminent).tint(
            Ink.primary
          ).foregroundStyle(Ink.canvas)
          Text(
            "See sleep, workouts, steps and heart trends together. Readings stay on your iPhone."
          ).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
        if !note.isEmpty { Text(note).font(TypeStyle.caption).foregroundStyle(Ink.warning) }
        if days.isEmpty && reading {
          WorkingLabel(title: "Reading health data").frame(maxWidth: .infinity)
        }
        if !days.isEmpty && (enabled || !index.exercises.isEmpty) {
          HealthChart(
            days: days, selection: $selection, onSleep: { panel = .sleep },
            onTraining: { panel = .logs })
          Divider()
          if let selected {
            journal(selected)
          } else {
            trend(
              .cardio, \.cardio, unit: "mL/kg/min", symbol: "waveform.path.ecg",
              color: Ink.Data.running)
            Divider()
            trend(.heart, \.pulse, unit: "bpm", symbol: "heart.fill", color: Ink.Data.pulse)
            Divider()
            Button {
              panel = .logs
            } label: {
              Label("Training history", systemImage: "dumbbell").frame(
                maxWidth: .infinity, alignment: .leading
              ).frame(minHeight: 44)
              Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
          }
        }
        if enabled {
          Toggle("Use Apple Health", isOn: $enabled).tint(Ink.Data.running).font(TypeStyle.detail)
          Text(
            "Missing nights count as zero after noon. A period without sleep records stays blank. Pull down to refresh after syncing."
          ).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
        }
      }.padding(.horizontal, Measure.gutter).padding(.top, 64).padding(.bottom, 32)
    }
    .task(id: key) { await load() }
    .refreshable { await load() }
    .onChange(of: phase) { _, p in if p == .active && model.area == .health { refreshIfNeeded() } }
    .onChange(of: model.area) { _, p in if p == .health { refreshIfNeeded() } }
    .onChange(of: model.dailyRefresh) { _, _ in
      if model.area == .health {
        window = HealthWindow(window.span, through: .now)
        selection = cal.startOfDay(for: .now)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
      refreshIfNeeded()
    }
    .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
      window = HealthWindow(window.span, through: .now)
      selection = nil
    }
    .sheet(item: $panel) { p in
      NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            switch p {
            case .sleep: sleepDetails
            case .logs: training
            case .heart: history(\.pulse, "bpm", Ink.Data.pulse)
            case .cardio: history(\.cardio, "mL/kg/min", Ink.Data.running)
            case .add:
              if let date = selection {
                SleepEditor(date: date) {
                  panel = nil
                  revision += 1
                }
              }
            }
          }.padding(Measure.gutter)
        }.background(Ink.canvas).navigationTitle(p.rawValue).navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { panel = nil } }
          }
      }.presentationDetents(p == .add ? [.medium, .large] : [.large]).presentationDragIndicator(
        .visible)
    }
  }
  private func refreshIfNeeded() {
    guard !reading else { return }
    if let last = window.days.last, cal.isDate(last, inSameDayAs: lastRead),
      !cal.isDateInToday(last)
    {
      window = HealthWindow(window.span, through: .now)
      selection = nil
    } else if Date().timeIntervalSince(lastRead) > 60 {
      revision += 1
    }
  }
  private func resize(_ span: HealthSpan) {
    var last = window.days.last!
    if let selection, selection < cal.date(byAdding: .day, value: 1 - span.rawValue, to: last)! {
      last = min(Date(), cal.date(byAdding: .day, value: span.rawValue / 2, to: selection)!)
    }
    window = HealthWindow(span, through: last)
  }
  private func move(_ step: Int) {
    let last = cal.date(byAdding: .day, value: window.span.rawValue * step, to: window.days.last!)!
    selection = nil
    window = HealthWindow(window.span, through: min(last, .now))
  }
  private var navigation: some View {
    HStack(spacing: 0) {
      if let selection {
        Text(selection.formatted(.dateTime.weekday(.abbreviated).day().month())).font(
          TypeStyle.headline)
        Spacer()
        Button("Done") { self.selection = nil }.font(TypeStyle.detail).frame(minHeight: 44)
      } else {
        Text(window.start..<window.days.last!, format: .interval.day().month(.abbreviated).year())
          .font(TypeStyle.label).minimumScaleFactor(0.7)
        Spacer(minLength: 0)
        if !latest {
          Button("Today") { window = HealthWindow(window.span, through: .now) }.font(
            TypeStyle.detail)
        }
        ForEach([-1, 1], id: \.self) { step in
          Button {
            move(step)
          } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right").glyph(15).frame(
              width: 44, height: 44)
          }
          .accessibilityLabel(step < 0 ? "Previous period" : "Next period").disabled(
            latest && step > 0)
        }
      }
    }.lineLimit(1)
  }
  private func load() async {
    let request = key
    reading = true
    note = ""
    days = []
    index = CalendarIndex()
    defer { if key == request { reading = false } }
    let connection = model.connection
    async let remote = CalendarIndex.load(request.window, from: connection)
    var data = DeviceHealth.Reading(days: request.window.days.map(HealthDay.init))
    var errors: [String] = []
    if request.enabled {
      do { data = try await DeviceHealth.shared.read(request.window) } catch {
        errors.append(error.localizedDescription)
      }
    }
    // The local chart should be readable while the server fetches the training log.
    guard key == request, !Task.isCancelled else { return }
    if request.enabled { days = data.days }
    let local: CalendarIndex
    do { local = try await remote } catch {
      local = CalendarIndex()
      errors.append(error.localizedDescription)
    }
    guard key == request, !Task.isCancelled else { return }
    for i in data.days.indices {
      let date = data.days[i].id
      for log in local.days[date]?.logs ?? [] {
        data.days[i].includeLog(id: log.id, seconds: log.duration ?? 0, linked: data.linked)
      }
    }
    note = errors.joined(separator: "\n")
    index = local
    days = data.days
    lastRead = .now
  }

  private func trend(
    _ page: Panel, _ field: KeyPath<HealthDay, Double?>, unit: String, symbol: String, color: Color
  ) -> some View {
    let value = page == .heart ? days.mean(field) : days.compactMap { $0[keyPath: field] }.last
    return Button {
      panel = page
    } label: {
      HStack(spacing: 10) {
        Image(systemName: symbol).foregroundStyle(color)
        VStack(alignment: .leading, spacing: 3) {
          Text(page.rawValue).font(TypeStyle.detail)
          Text((page == .heart ? "Average · " : "Latest · ") + unit).font(.caption).foregroundStyle(
            Ink.secondary)
        }
        Spacer(minLength: 1)
        if value != nil && !size.isAccessibilitySize {
          spark(field, color).frame(width: 84, height: 35).accessibilityHidden(true)
        }
        Text(
          value.map { $0.formatted(.number.precision(.fractionLength(page == .heart ? 0 : 1))) }
            ?? "—"
        ).font(TypeStyle.label)
        Image(systemName: "chevron.right").glyph(11).foregroundStyle(.tertiary)
      }.frame(minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
  private func spark(_ field: KeyPath<HealthDay, Double?>, _ color: Color) -> some View {
    let values = days.compactMap { $0[keyPath: field] }
    return Chart(days) { day in
      if let n = day[keyPath: field] {
        LineMark(x: .value("Day", day.id), y: .value("Reading", n)).lineStyle(
          StrokeStyle(lineWidth: 1.6))
        PointMark(x: .value("Day", day.id), y: .value("Reading", n)).symbolSize(8)
      }
    }.chartXScale(domain: window.start...window.end).chartYScale(
      domain: ((values.min() ?? 0) - 0.5)...((values.max() ?? 0) + 0.5)
    ).chartXAxis(.hidden).chartYAxis(.hidden).foregroundStyle(color)
  }
  @ViewBuilder private func history(
    _ field: KeyPath<HealthDay, Double?>, _ unit: String, _ color: Color
  ) -> some View {
    if days.mean(field) == nil {
      Text("No readings in this period. Check access in Health.")
    } else {
      spark(field, color).frame(height: 150)
      ForEach(days.reversed()) { day in
        if let value = day[keyPath: field] {
          LabeledContent(
            day.id.formatted(date: .abbreviated, time: .omitted),
            value: value.formatted(.number.precision(.fractionLength(0...1))) + " " + unit)
        }
      }
    }
  }
  @ViewBuilder private func journal(_ day: HealthDay) -> some View {
    Button {
      panel = .sleep
    } label: {
      HStack {
        Label(day.slept == 0 ? "Missing night" : "Sleep", systemImage: "moon.fill").foregroundStyle(
          Ink.Data.sleep)
        Spacer()
        Text(healthDuration(day.slept))
        Image(systemName: "chevron.right").glyph(12)
      }
    }.frame(minHeight: 44)
    ForEach(day.moves) { move in
      LabeledContent {
        Text(
          [
            move.km.map { $0.formatted(.number.precision(.fractionLength(1))) + " km" },
            healthDuration(move.seconds),
          ].compactMap { $0 }.joined(separator: " · "))
      } label: {
        Text(move.name).foregroundStyle(Ink.Data.movement(move.name))
        if let start = move.start { Text(start, style: .time) }
      }
    }
    if let steps = day.steps { LabeledContent("Steps", value: Int(steps).formatted()) }
    if let km = day.km {
      LabeledContent(
        "Walking and running", value: km.formatted(.number.precision(.fractionLength(1))) + " km")
    }
    if let pulse = day.pulse {
      LabeledContent("Resting heart rate", value: "\(Int(pulse.rounded())) bpm")
    }
    if let cardio = day.cardio {
      LabeledContent(
        "VO₂ max", value: cardio.formatted(.number.precision(.fractionLength(1))) + " mL/kg/min")
    }
    ForEach(index.days[day.id]?.logs ?? []) { log in Text(log.item.body).font(TypeStyle.detail) }
  }
  private func typicalTime(_ wake: Bool) -> String? {
    let times: [Int] = days.compactMap { d in
      let intervals = d.sleep.filter { $0.stage != .awake }
      guard let date = wake ? intervals.last?.end : intervals.first?.start else { return nil }
      let hour = cal.component(.hour, from: date)
      return (hour >= 18 && !wake ? hour - 24 : hour) * 60 + cal.component(.minute, from: date)
    }
    guard !times.isEmpty else { return nil }
    let minutes = (Int((Double(times.reduce(0, +)) / Double(times.count)).rounded()) + 1440) % 1440
    return String(format: "%02d:%02d", minutes / 60, minutes % 60)
  }
  @ViewBuilder private var sleepDetails: some View {
    if let d = selected {
      Text(d.id.formatted(date: .complete, time: .omitted)).font(TypeStyle.headline)
      Text(healthDuration(d.slept)).font(TypeStyle.value)
      if d.slept == 0 {
        Text("No record. This night counts as zero until sleep is added or synced.")
        Button("Add sleep") { panel = .add }.buttonStyle(.glass)
      } else if d.slept == nil {
        Text("No sleep reading available.")
      } else {
        ForEach(["Unspecified", "Core", "Deep", "REM", "Awake"].indices, id: \.self) { i in
          let parts = d.sleep.filter { $0.stage.rawValue == i }
          if !parts.isEmpty {
            LabeledContent(
              ["Unspecified", "Core", "Deep", "REM", "Awake"][i],
              value: healthDuration(parts.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }))
          }
        }
      }
    } else {
      let nights = days.compactMap(\.slept)
      LabeledContent("Nightly average", value: healthDuration(days.mean(\.slept)))
      if let bedtime = typicalTime(false), let wake = typicalTime(true) {
        LabeledContent("Average sleep onset", value: bedtime)
        LabeledContent("Average wake time", value: wake)
      }
      LabeledContent("Nights included", value: "\(nights.count)")
      LabeledContent("Counted as zero", value: "\(nights.filter{$0==0}.count)")
      ForEach(days.reversed()) { d in
        Button {
          selection = d.id
          panel = nil
        } label: {
          HStack {
            Text(d.id.formatted(date: .abbreviated, time: .omitted))
            Spacer()
            Text(d.slept == 0 ? "Missing · 0h" : healthDuration(d.slept))
          }
        }.frame(minHeight: 44)
      }
    }
  }
  @ViewBuilder private var training: some View {
    let list = selected.map { [$0] } ?? days
    let moves = list.flatMap(\.moves)
    if moves.isEmpty { Text("No workouts recorded.") }
    ForEach(Set(moves.map(\.name)).sorted(), id: \.self) { name in
      let group = moves.filter { $0.name == name }
      let km = group.compactMap(\.km).reduce(0, +)
      LabeledContent(
        name + " · " + String(group.count),
        value: healthDuration(group.reduce(0) { $0 + $1.seconds })
          + (km > 0 ? " · " + km.formatted(.number.precision(.fractionLength(1))) + " km" : ""))
    }
    ForEach(index.exercises.keys.sorted { $0.name < $1.name }, id: \.self) { key in
      ExerciseTrend(measure: key, days: index.exercises[key] ?? [:]) { date in
        selection = date
        panel = nil
      }
    }
    ForEach(list.reversed()) { d in
      ForEach(index.days[d.id]?.logs ?? []) { log in
        Text(d.id.formatted(date: .abbreviated, time: .omitted)).font(TypeStyle.headline)
        Text(log.item.body).font(TypeStyle.detail)
      }
    }
  }
}

private struct SleepEditor: View {
  let date: Date
  let saved: () -> Void
  @State private var start: Date
  @State private var end: Date
  @State private var error = ""
  @State private var saving = false
  init(date: Date, saved: @escaping () -> Void) {
    self.date = date
    self.saved = saved
    _start = State(initialValue: date)
    _end = State(
      initialValue: min(Date(), Calendar.current.date(byAdding: .hour, value: 7, to: date)!))
  }
  var body: some View {
    DatePicker(
      "Fell asleep", selection: $start,
      in: Calendar.current.date(
        byAdding: .hour, value: -6, to: date)!...date.addingTimeInterval(64800))
    DatePicker(
      "Woke up", selection: $end,
      in:
        date...min(
          Date(), Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: date)!))
    Text(error).foregroundStyle(Ink.warning)
    Button("Save to Apple Health") {
      saving = true
      Task {
        defer { saving = false }
        do {
          try await DeviceHealth.shared.addSleep(start: start, end: end)
          saved()
        } catch { self.error = error.localizedDescription }
      }
    }.buttonStyle(.glass).disabled(saving || end <= start)
  }
}
