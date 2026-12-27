import ParallaxLogic
import SwiftUI

struct HealthPage: View {
  @Environment(Session.self) private var model
  @Environment(\.scenePhase) private var phase
  @Environment(\.dynamicTypeSize) private var size
  @AppStorage("health.showSteps") private var showSteps = false
  @AppStorage("useHealth") private var enabled = false
  @AppStorage("training.inprogress") private var pending = Data()
  @State private var window = HealthWindow(.week, through: .now)
  @State private var selection: Date?
  @State private var records: [HealthDay] = []
  @State private var focus: ClosedRange<Date>?
  @State private var scroll = ScrollPosition()
  private var days: [HealthDay] {
    guard let focus else { return records }
    return records.filter { focus.contains($0.id) }
  }
  @State private var index = CalendarIndex()
  @State private var reading = false
  @State private var note = ""
  @State private var revision = 0
  @State private var panel: Panel?
  @State private var lastRead = Date.distantPast
  private enum Panel: String, Identifiable {
    case sleep = "Sleep"
    case logs = "Training"
    case meditation = "Meditation"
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
          Text(
            "To see sleep, meditation, steps and heart trends, open Settings → Health & workouts."
          )
          .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
        if !note.isEmpty { Text(note).font(TypeStyle.caption).foregroundStyle(Ink.warning) }
        if days.isEmpty && reading {
          WorkingLabel(title: "Reading health data").frame(maxWidth: .infinity)
        }
        if !days.isEmpty && (enabled || !index.exercises.isEmpty) {
          HealthChart(
            days: days, selection: $selection, showSteps: showSteps, onSleep: { panel = .sleep },
            onTraining: { panel = .logs },
            onMeditation: enabled ? { panel = .meditation } : nil,
            openPeriod: { dates in
              selection = nil
              focus = dates
            })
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
      }.padding(.horizontal, Measure.gutter).padding(.top, 64).padding(.bottom, 32)
    }
    .scrollPosition($scroll)
    .onChange(of: focus) { scroll.scrollTo(edge: .top) }
    .onChange(of: window) { focus = nil }
    .onChange(of: selection) { _, date in
      if let date, focus == nil, records.count > 31 {
        focus =
          HealthPeriod.groups(records, monthly: window.span == .year)
          .first { $0.dates.contains(date) }?.dates
      }
    }
    .task(id: key) { await load() }
    .refreshable { await load() }
    .onChange(of: phase) { _, p in if p == .active && model.area == .health { refreshIfNeeded() } }
    .onChange(of: model.area) { _, p in if p == .health { refreshIfNeeded() } }
    .onChange(of: model.dailyRefresh) { _, _ in
      if model.area == .health {
        focus = nil
        window = HealthWindow(window.span, through: .now)
        selection = nil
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
            case .meditation: MeditationHistory(days: selected.map { [$0] } ?? days)
            case .heart:
              HealthTrendChart(days: days, field: \.pulse, unit: "bpm", color: Ink.Data.pulse)
            case .cardio:
              HealthTrendChart(
                days: days, field: \.cardio, unit: "mL/kg/min", color: Ink.Data.running)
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
    let last = focus?.upperBound ?? window.days.last!
    focus = nil
    selection = nil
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
      } else if let focus {
        Button(window.span == .year ? "All months" : "All weeks", systemImage: "chevron.left") {
          self.focus = nil
        }.font(TypeStyle.detail).frame(minHeight: Measure.hit)
        Spacer()
        if focus.lowerBound == focus.upperBound {
          Text(focus.lowerBound.formatted(date: .abbreviated, time: .omitted))
        } else {
          Text(
            focus.lowerBound..<focus.upperBound, format: .interval.day().month(.abbreviated).year()
          )
          .font(TypeStyle.label).minimumScaleFactor(0.7)
        }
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
    records = []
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
    if let error = data.meditationError { errors.append("Mindful Minutes unavailable. " + error) }
    if request.enabled { records = data.days }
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
    records = data.days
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
          HealthTrendChart(days: days, field: field, unit: unit, color: color, compact: true).frame(
            width: 84, height: 35
          ).accessibilityHidden(true)
        }
        Text(
          value.map { $0.formatted(.number.precision(.fractionLength(page == .heart ? 0 : 1))) }
            ?? "—"
        ).font(TypeStyle.label)
        Image(systemName: "chevron.right").glyph(11).foregroundStyle(.tertiary)
      }.frame(minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(.plain)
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
        Text("Colours identify sleep stages. Darker shades don’t mean better sleep.")
          .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        ForEach([SleepPart.Stage.awake, .rem, .core, .deep, .unspecified], id: \.self) { stage in
          let parts = d.sleep.filter { $0.stage == stage }
          if !parts.isEmpty {
            LabeledContent {
              Text(healthDuration(parts.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }))
            } label: {
              HStack {
                Circle().fill(Ink.Data.stage(stage)).frame(width: 9, height: 9)
                Text(stage == .unspecified ? "Asleep without stage data" : stage.title)
              }
            }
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
    let visibleDates = Set(days.map(\.id))
    ForEach(index.exercises.keys.sorted { $0.name < $1.name }, id: \.self) { key in
      let sessions = (index.exercises[key] ?? [:]).filter { visibleDates.contains($0.key) }
      if !sessions.isEmpty {
        ExerciseTrend(measure: key, days: sessions) { date in
          selection = date
          panel = nil
        }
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

struct HealthSettings: View {
  @AppStorage("useHealth") private var enabled = false
  @AppStorage("health.showSteps") private var showSteps = false
  var body: some View {
    Form {
      Section {
        Toggle("Use Apple Health", isOn: $enabled)
      } footer: {
        Text(
          "Show sleep, activity, Mindful Minutes and heart readings from this iPhone. Readings stay on this device. Missing nights count as zero after noon. A period without sleep records stays blank."
        )
      }
      Section("Charts") {
        Toggle("Show steps on chart", isOn: $showSteps)
      }
      Section("Workouts") {
        Text(
          "With Apple Health on, Bok saves finished workouts to Health by default. You can turn this off for a workout your Watch is recording. Discarded sessions aren’t saved."
        )
        .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
    }.tint(Ink.Data.running).navigationTitle("Health & workouts")
  }
}
