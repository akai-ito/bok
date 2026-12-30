import ParallaxLogic
import SwiftUI

struct HealthPage: View {
  @Environment(Session.self) private var model
  @Environment(\.scenePhase) private var phase
  @Environment(\.dynamicTypeSize) private var size
  @AppStorage("health.showSteps") private var showSteps = false
  @AppStorage("health.zones") private var zones = false
  @AppStorage("useHealth") private var enabled = false
  @AppStorage("training.inprogress") private var pending = Data()
  private struct Position {
    var day = Calendar(identifier: .gregorian).startOfDay(for: .now) {
      didSet {
        if day < window.start || day >= window.end || window.calendar.timeZone != TimeZone.current {
          window = HealthWindow(window.span, containing: day)
        }
      }
    }
    var window = HealthWindow(.week, containing: .now)
  }
  @State private var position = Position()
  private var selected: Date {
    get { position.day }
    nonmutating set { position.day = newValue }
  }
  @State private var today = Calendar(identifier: .gregorian).startOfDay(for: .now)
  private var span: HealthSpan {
    get { position.window.span }
    nonmutating set { position.window = HealthWindow(newValue, containing: selected) }
  }
  @State private var parent: HealthSpan?
  @State private var panel: HealthRoute?
  @State private var scroll = ScrollPosition()
  @State private var revision = 0
  @State private var changed = 0
  @State private var logFailed = false
  @State private var observationFailed = false
  @State private var device: DeviceHealth.Reading?
  @State private var logs: CalendarIndex?
  @State private var deviceScope: Scope?
  @State private var logScope: Scope?
  @State private var checkingDevice = false
  @State private var checkingLogs = false
  @State private var deviceID = UUID()
  @State private var logID = UUID()

  private struct Scope: Equatable {
    let account: UUID
    let window: HealthWindow
    let today: Date
    let enabled: Bool
  }
  private struct Request: Equatable {
    let scope: Scope
    let active: Bool
    let version, revision: Int
    var observation = 0
    var zones = false
  }
  private var active: Bool { model.area == .health && phase == .active }
  private var window: HealthWindow { position.window }
  private var scope: Scope {
    Scope(account: model.account, window: window, today: today, enabled: enabled)
  }
  private var logKey: Request {
    Request(scope: scope, active: active, version: model.dailyRefresh, revision: revision)
  }
  private var deviceKey: Request {
    var key = logKey
    key.observation = changed
    key.zones = zones
    return key
  }
  private var current: DeviceHealth.Reading? { deviceScope == scope ? device : nil }
  private var index: CalendarIndex? { logScope == scope ? logs : nil }
  private var days: [HealthDay] {
    let data = current
    let local = index
    // An empty set log arriving first is not a report of zero Apple Health activity.
    if enabled && deviceScope != scope && local?.days.isEmpty != false { return [] }
    guard data != nil || local != nil else { return [] }
    var rows = data?.days ?? window.days.filter { $0 <= today }.map(HealthDay.init)
    guard let local else { return rows }
    for i in rows.indices {
      for log in local.days[rows[i].id]?.logs ?? [] {
        rows[i].includeLog(id: log.id, seconds: log.duration ?? 0, linked: data?.linked ?? [])
      }
    }
    return rows
  }
  private var warning: String {
    var lines: [String] = []
    if logScope == scope && logFailed {
      lines.append(
        enabled && current != nil
          ? "Bok set log unavailable. Showing Apple Health only." : "Bok set log unavailable.")
    }
    if enabled && deviceScope == scope && device == nil {
      lines.append("Apple Health unavailable.")
    }
    if let failures = current?.failures, !failures.isEmpty {
      lines.append("Unavailable · " + failures.joined(separator: ", "))
    }
    if enabled && observationFailed { lines.append("Automatic updates paused.") }
    return lines.joined(separator: " ")
  }
  private var available: Bool {
    index != nil || (current != nil && current?.failures.contains("Workouts") == false)
  }
  private func retry() { revision += 1 }
  var body: some View {
    let rows = days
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
            }.padding(14).glass()
          }
        }
        Picker(
          "Range",
          selection: Binding(
            get: { span },
            set: {
              span = $0
              parent = nil
            })
        ) {
          ForEach(HealthSpan.allCases, id: \.self) { s in Text(s.title).tag(s) }
        }.pickerStyle(.segmented)
        navigation
        if !enabled {
          Text("For sleep, meditation and heart readings, open Settings → Health & workouts.")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
        if !warning.isEmpty { HealthWarning(message: warning, retry: retry) }
        if rows.isEmpty && (checkingDevice || checkingLogs) {
          WorkingLabel(title: "Reading health data").frame(maxWidth: .infinity)
        } else if !rows.isEmpty && (enabled || model.connection != nil) {
          HealthChart(
            window: window, days: rows, selected: $position.day, showSteps: showSteps,
            useHealth: enabled, trainingAvailable: available, open: { panel = $0 },
            month: { date in
              parent = span
              if !window.calendar.isDate(date, equalTo: selected, toGranularity: .month) {
                selected = date
              }
              span = .month
            })
          if enabled {
            if let limit = current?.limited, limit > window.start {
              Text(
                "Sleep access starts " + limit.formatted(date: .abbreviated, time: .omitted) + "."
              ).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            }
            VStack(spacing: Measure.gap) {
              trend(
                .cardio, \.cardio, unit: "mL/kg/min", symbol: "waveform.path.ecg",
                color: Ink.Data.running)
              Divider()
              trend(.pulse, \.pulse, unit: "bpm", symbol: "heart.fill", color: Ink.Data.pulse)
            }.healthCard()
          }
        }
      }.padding(.horizontal, Measure.gutter).padding(.top, 64).padding(.bottom, 32)
    }
    .scrollPosition($scroll)
    .onChange(of: window) { scroll.scrollTo(edge: .top) }
    .task(id: deviceKey) { await readPhone(deviceKey) }
    .task(id: logKey) { await readLog(logKey) }
    .task(id: ObserverKey(active: active && enabled, zones: zones, retry: revision)) {
      await observe()
    }
    .task(id: active) { await watchClock() }
    .refreshable {
      async let phone: Void = readPhone(deviceKey)
      async let server: Void = readLog(logKey)
      _ = await (phone, server)
    }
    .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in tick() }
    .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in tick()
    }
    .onChange(of: model.connection) {
      logs = nil
      logScope = nil
      revision += 1
    }
    .onChange(of: enabled) {
      panel = nil
      device = nil
      deviceScope = nil
      logs = nil
      logScope = nil
    }
    .sheet(item: $panel) { route in
      HealthDetails(
        first: route, days: rows, window: window, useHealth: enabled, retry: retry, message: warning
      ) { p in
        extra(p, rows)
      }.callInset(model.liveVoice, dismiss: { panel = nil })
    }
  }

  @ViewBuilder private func extra(_ route: HealthRoute, _ rows: [HealthDay]) -> some View {
    switch route {
    case .add(let date):
      SleepEditor(date: date) {
        panel = nil
        changed += 1
      }
    case .activity(let date, let id):
      if let move = rows.first(where: { $0.id == date })?.moves.first(where: {
        $0.id.uuidString == id
      }) {
        if let link = move.logID,
          let sets = index?.days[date]?.logs.first(where: { $0.id.lowercased() == link })
        {
          Text("Logged sets").font(TypeStyle.headline)
          Text(sets.item.body).font(TypeStyle.detail)
        }
        if #available(iOS 27.0, *), enabled, move.start != nil, move.zones.isEmpty {
          ZoneAccess()
        }
      }
    case .training:
      if let index, !index.exercises.isEmpty {
        Text("Exercises").font(TypeStyle.headline)
        ForEach(index.exercises.keys.sorted { $0.name < $1.name }, id: \.self) { measure in
          ExerciseTrend(measure: measure, days: index.exercises[measure] ?? [:]) { date in
            guard date <= today else { return }
            panel = nil
            selected = date
            if span == .quarter || span == .year {
              parent = span
              span = .month
            }
          }
        }
      }
    default: EmptyView()
    }
  }
  private var navigation: some View {
    let currentPeriod = window.end > today
    return VStack(alignment: .leading, spacing: 0) {
      if let parent {
        Button(parent.title, systemImage: "chevron.left") {
          span = parent
          self.parent = nil
        }.font(TypeStyle.filter).frame(minHeight: 44)
      }
      let layout =
        size.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 0))
      layout {
        Text(window.label).font(TypeStyle.title).lineLimit(2).minimumScaleFactor(0.76)
        if !size.isAccessibilitySize { Spacer(minLength: 2) }
        HStack(spacing: 1) {
          if checkingDevice || checkingLogs {
            ProgressView().controlSize(.small).accessibilityLabel("Updating Health")
          }
          if !currentPeriod || selected != today {
            Button("Today") {
              selected = today
              parent = nil
            }.font(TypeStyle.detail).frame(minWidth: 44, minHeight: 44)
          }
          ForEach([-1, 1], id: \.self) { step in
            Button {
              selected = window.shifting(selected, by: step, today: today)
              parent = nil
            } label: {
              Image(systemName: step < 0 ? "chevron.left" : "chevron.right").glyph(15).frame(
                width: 44, height: 44)
            }.accessibilityLabel(step < 0 ? "Previous period" : "Next period").disabled(
              currentPeriod && step > 0)
          }
        }
      }
    }
  }

  // A later request wins even when a pull and a HealthKit change have the same date.
  private func readPhone(_ request: Request) async {
    guard request.active, request.scope.enabled, request == deviceKey else { return }
    let id = UUID()
    deviceID = id
    checkingDevice = true
    defer { if deviceID == id { checkingDevice = false } }
    let result: DeviceHealth.Reading?
    do {
      result = try await DeviceHealth.shared.read(request.scope.window, zones: request.zones)
    } catch { result = nil }
    guard !Task.isCancelled, deviceID == id, deviceKey == request else { return }
    deviceScope = request.scope
    device = result
  }
  private func readLog(_ request: Request) async {
    guard request.active, request == logKey else { return }
    guard let connection = model.connection else {
      logs = nil
      logFailed = false
      return
    }
    let id = UUID()
    logID = id
    checkingLogs = true
    defer { if logID == id { checkingLogs = false } }
    let result: CalendarIndex?
    do { result = try await CalendarIndex.workouts(request.scope.window, from: connection) } catch {
      result = nil
    }
    guard !Task.isCancelled, logID == id, request == logKey, model.connection == connection else {
      return
    }
    logScope = request.scope
    logs = result
    logFailed = result == nil
  }
  private struct ObserverKey: Equatable {
    let active, zones: Bool
    let retry: Int
  }
  private func observe() async {
    guard enabled && active else { return }
    do {
      let changes = try await DeviceHealth.shared.changes(zones: zones)
      observationFailed = false
      for try await _ in changes {
        try await Task.sleep(for: .milliseconds(300))
        guard active && enabled else { return }
        changed += 1
      }
    } catch {
      if !Task.isCancelled { observationFailed = true }
    }
  }
  private func tick() {
    let cal = Calendar(identifier: .gregorian)
    let now = cal.startOfDay(for: .now)
    if selected == today && panel == nil {
      selected = now
    } else {
      selected = min(now, cal.startOfDay(for: selected))
    }
    today = now
    changed += 1
  }
  private func watchClock() async {
    guard active else { return }
    if !Calendar.current.isDateInToday(today) { tick() }
    while !Task.isCancelled {
      let cal = Calendar(identifier: .gregorian)
      let now = Date()
      let noon = cal.date(bySettingHour: 12, minute: 0, second: 0, of: now)!
      let next = noon > now ? noon : cal.dateInterval(of: .day, for: now)!.end
      do { try await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow))) } catch { return }
      tick()
    }
  }
  private func trend(
    _ page: HealthRoute, _ field: KeyPath<HealthDay, Double?>, unit: String, symbol: String,
    color: Color
  ) -> some View {
    let value = page == .pulse ? days.mean(field) : days.compactMap { $0[keyPath: field] }.last
    return Button {
      panel = page
    } label: {
      HStack(spacing: 10) {
        Image(systemName: symbol).foregroundStyle(color)
        VStack(alignment: .leading, spacing: 3) {
          Text(page.title).font(TypeStyle.detail)
          Text((page == .pulse ? "Average · " : "Latest · ") + unit).font(.caption).foregroundStyle(
            Ink.secondary)
        }
        Spacer(minLength: 1)
        if value != nil && size <= .xLarge {
          HealthTrendChart(
            days: days, field: field, unit: unit, color: color, compact: true, span: span
          ).frame(
            minWidth: 36, maxWidth: 84, minHeight: 35, maxHeight: 35
          ).layoutPriority(-1).accessibilityHidden(true)
        }
        Text(
          value.map { $0.formatted(.number.precision(.fractionLength(page == .pulse ? 0 : 1))) }
            ?? "—"
        ).font(TypeStyle.label)
        Image(systemName: "chevron.right").glyph(11).foregroundStyle(.tertiary)
      }.frame(minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(.plain)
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
    let calendar = Calendar.current
    let previous = calendar.date(byAdding: .day, value: -1, to: date)!
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: date)!
    let latest = max(date, min(Date(), tomorrow.addingTimeInterval(-1)))
    DatePicker(
      "Fell asleep", selection: $start, in: previous...latest)
    DatePicker(
      "Woke up", selection: $end, in: date...latest)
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
          "Show sleep, activity, Mindful Minutes and heart readings from this iPhone. Readings stay on this device. Sleep counts toward the day you wake up. Days without sleep count as 0h after noon. A period without sleep records stays blank."
        )
      }
      if #available(iOS 27.0, *), enabled {
        Section("Heart rate zones") { ZoneAccess(settings: true) }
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

private struct ZoneAccess: View {
  var settings = false
  @AppStorage("health.zones") private var zones = false
  @State private var asking = false
  @State private var failure = false
  var body: some View {
    if !zones {
      Button("Enable heart rate zones", systemImage: "heart.text.square") {
        asking = true
        Task {
          defer { asking = false }
          do {
            try await DeviceHealth.shared.requestZones()
            zones = true
            failure = false
          } catch { failure = true }
        }
      }.disabled(asking).frame(minHeight: 44)
      Text(
        failure
          ? "Couldn’t request heart rate access. Try again."
          : "Allow Heart Rate to see time in each zone for supported workouts. Readings stay on this iPhone."
      ).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
    } else if settings {
      Toggle("Show heart rate zones", isOn: $zones)
      Text("Manage Heart Rate access for Bok in Apple Health.").font(TypeStyle.caption)
        .foregroundStyle(Ink.secondary)
    } else {
      Text("No zones available for this workout. Check Bok’s Heart Rate access in Apple Health.")
        .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
    }
  }
}
