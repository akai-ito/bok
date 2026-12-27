import ActivityKit
import SwiftUI

struct Training: View {
  @Environment(Session.self) var m
  struct Entry: Codable, Identifiable, Equatable {
    var id = UUID()
    let exercise: String
    let amount: Double
    let unit: String
    let weight: Double?
  }
  @State private var sets: [Entry] = []
  @State private var lastSet = Date()
  @State private var recorded = 0
  @AppStorage("training.inprogress") private var pending = Data()
  struct Progress: Codable {
    let started, day, last: Date
    let sets: [Entry]
    let rounds: Int
    var server: String?
    var id: UUID?
  }
  @State private var name = ""
  @State private var amount = "10"
  @State private var unit = "reps"
  @State private var weight = ""
  @State private var note = ""
  @State private var saving = false
  @State private var started = Date()
  @State private var sessionID = UUID()
  @State private var rounds = 1
  @State private var blocked: String?
  private enum Field: Hashable { case name, amount, weight }
  @FocusState private var typing: Field?

  private var exercise: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var kg: Double? { Double(weight.replacingOccurrences(of: ",", with: ".")) }
  private var valid: Bool {
    guard (1...100).contains(exercise.unicodeScalars.count), let n = Int(amount),
      (1...10000).contains(n),
      (sets.count + 1) * rounds <= 1000
    else { return false }
    return weight.isEmpty || (kg.map { $0.isFinite && (0...5000).contains($0) } ?? false)
  }
  private func choose(_ entry: Entry) {
    name = entry.exercise
    amount = String(Int(entry.amount))
    unit = entry.unit
    weight = entry.weight.map { String($0) } ?? ""
    typing = nil
  }
  private func clearExercise() {
    name = ""
    amount = "10"
    unit = "reps"
    weight = ""
  }
  private func record() {
    guard valid, let n = Int(amount) else { return }
    typing = nil
    note = ""
    lastSet = .now
    recorded += 1
    sets.append(Entry(exercise: exercise, amount: Double(n), unit: unit, weight: kg))
  }

  var body: some View {
    @Bindable var m = m
    Form {
      if let blocked {
        Text(blocked).foregroundStyle(Ink.warning)
      } else {
        DatePicker("Training", selection: $m.trainingDate, displayedComponents: .date)
        Section {
          HStack {
            TextField("Exercise name", text: $name).focused($typing, equals: .name).submitLabel(
              .done)
            if !sets.isEmpty {
              Menu {
                ForEach(Array(Set(sets.map(\.exercise))).sorted(), id: \.self) { movement in
                  Button(movement) {
                    if let item = sets.last(where: { $0.exercise == movement }) { choose(item) }
                  }
                }
                Button("New exercise", systemImage: "plus") {
                  clearExercise()
                  typing = .name
                }
              } label: {
                Image(systemName: "chevron.up.chevron.down").glyph(14).frame(
                  width: Measure.hit, height: Measure.hit)
              }.accessibilityLabel("Exercises in this session")
            }
          }
          Picker("Unit", selection: $unit) {
            Text("Reps").tag("reps")
            Text("Seconds").tag("sec")
            Text("Metres").tag("m")
          }.pickerStyle(.segmented)
          HStack {
            TextField("Amount", text: $amount).keyboardType(.numberPad)
              .font(.title2.monospacedDigit()).focused($typing, equals: .amount).frame(
                minWidth: 52, maxWidth: 90)
            Text(unit).foregroundStyle(.secondary)
            Spacer()
            Stepper(
              "Adjust amount",
              value: Binding(
                get: { min(10000, max(1, Int(amount) ?? 1)) },
                set: {
                  amount = String($0)
                  typing = nil
                }
              ), in: 1...10000
            ).labelsHidden().fixedSize()
          }
          TextField("Weight, kg (optional)", text: $weight).keyboardType(.decimalPad).focused(
            $typing, equals: .weight)
          Button(action: record) {
            Label("Log set", systemImage: "plus").font(TypeStyle.label)
              .frame(maxWidth: .infinity, minHeight: 36)
          }.accessibilityLabel("Log set").disabled(!valid)
        }
        if !sets.isEmpty {
          Section {
            ForEach(sets) { entry in
              HStack {
                Text(entry.exercise)
                Spacer()
                let load = entry.weight.map { " · " + $0.formatted() + " kg" } ?? ""
                Text("\(Int(entry.amount)) \(entry.unit)" + load).monospacedDigit().foregroundStyle(
                  Ink.accent)
              }
            }
            .onDelete { sets.remove(atOffsets: $0) }
            Stepper(
              rounds == 1 ? "1 round" : "\(rounds) rounds",
              value: $rounds, in: 1...max(1, min(30, 1000 / max(1, sets.count))))
          } header: {
            let n = sets.count * rounds
            Text(n == 1 ? "1 set logged" : "\(n) sets logged")
          } footer: {
            if rounds > 1 { Text("Each round repeats every exercise above.") }
          }
          Button("Save training") { Task { await save() } }
          Button("Discard session", role: .destructive) {
            reset()
            clearExercise()
            note = ""
          }
        }
        Text(note.isEmpty ? "Close to resume later. Your Watch workout stays separate." : note)
          .font(TypeStyle.caption).foregroundStyle(.secondary)
      }
    }.disabled(saving).interactiveDismissDisabled(saving).scrollContentBackground(.hidden)
      .scrollDismissesKeyboard(.interactively)
      .sensoryFeedback(Feedback.record, trigger: recorded)
      .onAppear {
        guard !pending.isEmpty else { return }
        do {
          let old = try JSONDecoder().decode(Progress.self, from: pending)
          if let server = old.server, server != m.connection?.address {
            blocked = "Reconnect to the server where you started this session to resume it."
            return
          }
          sessionID = old.id ?? sessionID
          sets = old.sets
          started = old.started
          rounds = old.rounds
          lastSet = old.last
          m.trainingDate = old.day
          if let last = old.sets.last { choose(last) }
        } catch { blocked = "The unfinished session couldn’t be read. It has been left in place." }
      }
      .onChange(of: sets) { _, _ in persist() }
      .onChange(of: rounds) { _, _ in persist() }
      .onChange(of: m.trainingDate) { _, _ in persist() }
  }
  func persist() {
    guard blocked == nil else { return }
    guard !sets.isEmpty else {
      reset()
      return
    }
    do {
      pending = try JSONEncoder().encode(
        Progress(
          started: started, day: m.trainingDate, last: lastSet, sets: sets, rounds: rounds,
          server: m.connection?.address, id: sessionID))
      guard Calendar.current.isDateInToday(m.trainingDate),
        ActivityAuthorizationInfo().areActivitiesEnabled
      else {
        finishLive()
        return
      }
      let state = ActivityContent(
        state: TrainingActivity.ContentState(sets: sets.count * rounds, lastSet: lastSet),
        staleDate: Date().addingTimeInterval(7200))
      if !Activity<TrainingActivity>.activities.isEmpty {
        Task { await Self.updateLive(state) }
      } else {
        _ = try Activity.request(
          attributes: TrainingActivity(start: started), content: state, pushType: nil)
      }
    } catch { note = error.localizedDescription }
  }
  nonisolated static func updateLive(_ content: ActivityContent<TrainingActivity.ContentState>?)
    async
  {
    for activity in Activity<TrainingActivity>.activities {
      if let content {
        await activity.update(content)
      } else {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
    }
  }
  func finishLive() { Task { await Self.updateLive(nil) } }
  func reset() {
    pending = Data()
    sets = []
    rounds = 1
    started = Date()
    sessionID = UUID()
    finishLive()
  }
  func save() async {
    guard let c = m.connection else {
      note = "Connect your server first."
      return
    }
    guard !saving, blocked == nil, !sets.isEmpty else { return }
    let snapshot = pending
    saving = true
    defer { saving = false }
    do {
      struct Payload: Encodable {
        let id: UUID
        let name: String
        let day: String
        let duration: Double
        let sets: [Entry]
      }
      let data = try JSONEncoder().encode(
        Payload(
          id: sessionID, name: "Strength", day: m.trainingDate.dayID,
          duration: max(0, lastSet.timeIntervalSince(started).rounded()),
          sets: Array(repeating: sets, count: rounds).flatMap { $0 }))
      let _: Item = try await c.fetch("workouts", method: "POST", json: data)
      m.dailyRefresh += 1
      if snapshot == pending {
        reset()
        if m.sheet == .workout { m.sheet = nil }
      }
    } catch { note = error.localizedDescription }
  }
}

private enum Layer: String, CaseIterable {
  case plans = "Plans"
  case activity = "Activity"
  case sleep = "Sleep"
  var symbol: String {
    switch self {
    case .plans: "calendar"
    case .activity: "figure.run"
    case .sleep: "moon.fill"
    }
  }
}

private func activityStyle(_ name: String) -> (symbol: String, color: Color) {
  switch name {
  case "Strength": ("dumbbell", Ink.Data.strength)
  case "Yoga": ("figure.yoga", Ink.Data.yoga)
  case "Walking": ("figure.walk", Ink.Data.walking)
  case "Hiking": ("figure.hiking", Ink.Data.walking)
  case "Swimming": ("figure.pool.swim", Ink.Data.water)
  case "Cycling": ("figure.outdoor.cycle", Ink.Data.cycling)
  case "Rowing": ("figure.rower", Ink.Data.water)
  case "Running": ("figure.run", Ink.accent)
  default: ("figure.mixed.cardio", Ink.accent)
  }
}

private func durationText(_ minutes: Int) -> String {
  minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
}

struct CalendarPage: View {
  @Environment(Session.self) private var m
  @Environment(\.reducedMotion) private var reduce
  @AppStorage("useHealth") private var useHealth = false
  let health: Bool
  @State private var month = DisplayMonth.current
  @State private var selected: Date?
  @State private var showingPicker = false
  @State private var layers: Set<Layer>
  @State private var index = CalendarIndex()
  @State private var device = HealthIndex()
  @State private var serverNote = ""
  @State private var healthNote = ""
  @State private var loaded: CalendarReader.Key?
  @State private var loading = false
  @State private var reading = false

  init(health: Bool) {
    self.health = health
    _layers = State(initialValue: health ? [.activity] : [.plans])
  }
  private var key: CalendarReader.Key {
    .init(
      month: month.start, timeZone: month.calendar.timeZone, address: m.connection?.address,
      account: m.account, revision: m.dailyRefresh)
  }
  private var localMonth: Date? {
    useHealth && !layers.isDisjoint(with: [.sleep, .activity]) ? month.start : nil
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        monthControls
        if showingPicker {
          DatePicker(
            "Jump to date",
            selection: Binding(
              get: { selected ?? month.start },
              set: {
                show($0)
                showingPicker = false
              }
            ), displayedComponents: .date
          ).datePickerStyle(.graphical).tint(Ink.accent)
        } else {
          ViewThatFits(in: .horizontal) {
            switches
            ScrollView(.horizontal) { switches }.scrollIndicators(.hidden)
          }
          grid
          if !serverNote.isEmpty && !layers.isDisjoint(with: [.plans, .activity]) {
            Text(serverNote).font(TypeStyle.caption).foregroundStyle(Ink.warning)
          }
          if !healthNote.isEmpty {
            Text(healthNote).font(TypeStyle.caption).foregroundStyle(Ink.warning)
          }
          if reading || loading { WorkingLabel(title: "Loading month").frame(maxWidth: .infinity) }
          if let selected {
            dayDetails(selected)
          } else {
            overview
          }
          if health {
            Toggle("Use Apple Health", isOn: $useHealth).tint(Ink.accent)
              .font(TypeStyle.detail).padding(.top, 10)
            Text(
              "Workouts and sleep stay on this iPhone. Logging sets leaves your Watch workout unchanged."
            )
            .font(TypeStyle.caption).foregroundStyle(.secondary)
          }
        }
      }.padding(.horizontal, 21).padding(.top, 62).padding(.bottom, 24)
    }
    .task(id: key) { await loadServer(force: false) }
    .task(id: localMonth) { await loadHealth() }
    .refreshable {
      async let remote: Void = loadServer(force: true)
      async let local: Void = loadHealth()
      _ = await (remote, local)
    }
    .onChange(of: useHealth) { _, enabled in
      if !enabled { layers.remove(.sleep) }
    }
    .onChange(of: m.area, initial: true) { _, area in
      if health && area == .health && m.sheet != .workout { m.trainingDate = selected ?? .now }
    }
    .onChange(of: m.dailyRefresh) { _, _ in
      if health && m.area == .health {
        layers.insert(.activity)
        show(m.trainingDate)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
      show(selected ?? .now)
    }
  }

  private func loadServer(force: Bool) async {
    let request = key
    let currentMonth = month
    let connection = m.connection
    if loaded?.month != request.month || loaded?.address != request.address
      || loaded?.account != request.account || loaded?.timeZone != request.timeZone
    {
      index = CalendarIndex()
    }
    serverNote = ""
    loading = m.connection != nil
    defer { if request == key { loading = false } }
    do {
      if !force && loaded != nil { try await Task.sleep(for: .milliseconds(80)) }
      guard request == key else { return }
      let next = try await CalendarReader.shared.load(
        request, month: currentMonth, connection: connection, force: force)
      guard !Task.isCancelled, request == key else { return }
      index = next
      loaded = request
    } catch {
      if !Task.isCancelled && request == key {
        index = CalendarIndex()
        loaded = nil
        serverNote = error.localizedDescription
      }
    }
  }

  private func loadHealth() async {
    let date = localMonth
    healthNote = ""
    reading = false
    guard let date else {
      device = HealthIndex()
      return
    }
    reading = true
    defer { if date == localMonth { reading = false } }
    do {
      let next = try await DeviceHealth.shared.read(month)
      guard !Task.isCancelled, date == localMonth else { return }
      device = next
    } catch {
      if !Task.isCancelled && date == localMonth {
        device = HealthIndex()
        healthNote = error.localizedDescription
      }
    }
  }

  private func show(_ date: Date, overview: Bool = false) {
    let next = DisplayMonth(date)
    if next.start != month.start || next.calendar.timeZone != month.calendar.timeZone {
      device = HealthIndex()
      index = CalendarIndex()
      month = next
    }
    select(overview ? nil : date)
  }
  private func select(_ date: Date?) {
    selected = date.map { month.calendar.startOfDay(for: $0) }
    if health && m.area == .health && m.sheet != .workout { m.trainingDate = selected ?? .now }
  }
  private func move(_ offset: Int) {
    guard let date = month.calendar.date(byAdding: .month, value: offset, to: month.start) else {
      return
    }
    withAnimation(Rhythm.change(reduce)) { show(date, overview: true) }
  }
  private var monthControls: some View {
    HStack(spacing: 0) {
      chooseMonth
      Spacer(minLength: 4)
      Button("Today") {
        show(.now)
        showingPicker = false
      }.font(TypeStyle.detail).frame(minHeight: Measure.hit)
      if !showingPicker {
        arrow(-1, "chevron.left", "Previous month")
        arrow(1, "chevron.right", "Next month")
      }
    }
  }
  private var chooseMonth: some View {
    Button {
      withAnimation(Rhythm.change(reduce)) { showingPicker.toggle() }
    } label: {
      HStack(spacing: 7) {
        Text(month.start.formatted(.dateTime.month(.wide).year())).font(TypeStyle.title)
          .lineLimit(1).minimumScaleFactor(0.75)
        Image(systemName: showingPicker ? "chevron.up" : "chevron.down").glyph(12).foregroundStyle(
          .secondary)
      }.frame(minHeight: Measure.hit)
    }.accessibilityHint("Choose a date")
  }
  private func arrow(_ offset: Int, _ symbol: String, _ label: String) -> some View {
    Button {
      move(offset)
    } label: {
      Image(systemName: symbol).glyph(15).frame(width: Measure.hit, height: Measure.hit)
    }.accessibilityLabel(label)
  }
  private var switches: some View {
    HStack(spacing: 7) {
      ForEach(Layer.allCases, id: \.self) { layer in
        if layer != .sleep || useHealth {
          let on = layers.contains(layer)
          Button {
            withAnimation(Rhythm.change(reduce)) {
              if on { layers.remove(layer) } else { layers.insert(layer) }
            }
          } label: {
            ScopeLabel(title: layer.rawValue, selected: on, symbol: layer.symbol)
          }.buttonStyle(.plain).accessibilityLabel("Show " + layer.rawValue.lowercased())
            .accessibilityAddTraits(
              on ? .isSelected : [])
        }
      }
    }.fixedSize(horizontal: true, vertical: false)
      .sensoryFeedback(Feedback.selection, trigger: layers)
  }

  private var grid: some View {
    let days = month.days
    return LazyVGrid(
      columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 5
    ) {
      ForEach(month.weekdays, id: \.self) { weekday in
        Text(weekday).font(.caption).foregroundStyle(.secondary)
      }
      ForEach(-month.leading..<0, id: \.self) { _ in Color.clear.frame(height: Measure.hit) }
      ForEach(days.indices, id: \.self) { number in
        dateCell(days[number], number: number + 1)
      }
    }.id(month.start).transition(.opacity)
      .sensoryFeedback(Feedback.selection, trigger: selected)
      .simultaneousGesture(
        DragGesture(minimumDistance: 28).onEnded { drag in
          let dx = drag.translation.width
          if !showingPicker && drag.startLocation.x > 18
            && abs(dx) > max(48, 1.5 * abs(drag.translation.height))
          {
            move(dx > 0 ? -1 : 1)
          }
        })
  }

  private func dateCell(_ day: Date, number: Int) -> some View {
    let record = index.days[day]
    let event = layers.contains(.plans) && record?.events.isEmpty == false
    let night = layers.contains(.sleep) ? device.nights[day] : nil
    var sports: [String] = []
    if layers.contains(.activity) {
      sports = device.workouts[day]?.map(\.title) ?? []
      if record?.logs.isEmpty == false && !sports.contains("Strength") { sports.append("Strength") }
    }
    let confirmed = record?.confirmed == true
    let picked = selected == day
    var labels = sports
    if event { labels.append(confirmed ? "Plans" : "Tentative") }
    if let night { labels.append("Sleep " + durationText(night)) }
    let cell = DayMarker(
      number: number, today: month.calendar.isDateInToday(day), picked: picked,
      event: event, confirmed: confirmed, sports: sports, night: night)
    return Button {
      withAnimation(Rhythm.change(reduce)) { select(picked ? nil : day) }
    } label: {
      cell
    }.buttonStyle(.plain)
      .accessibilityIdentifier("Calendar day " + String(number))
      .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
      .accessibilityValue(labels.joined(separator: ", "))
      .accessibilityAddTraits(picked ? .isSelected : [])
  }

  @ViewBuilder private func dayDetails(_ day: Date) -> some View {
    let records = index.days[day]
    let events = layers.contains(.plans) ? records?.events ?? [] : []
    let logs = layers.contains(.activity) ? records?.logs ?? [] : []
    let workouts = layers.contains(.activity) ? device.workouts[day] ?? [] : []
    HStack {
      Text(day.formatted(.dateTime.weekday(.wide).month().day())).font(TypeStyle.headline)
      Spacer()
      Button("Month") { select(nil) }.font(TypeStyle.detail).foregroundStyle(Ink.secondary).frame(
        minHeight: Measure.hit)
    }
    if layers.contains(.sleep), let night = device.nights[day] {
      summary("Sleep the night before", "moon.fill", Ink.Data.sleep, durationText(night))
    }
    ForEach(events) { entry in PlanRow(entry: entry, showDate: false) }
    ForEach(workouts) { workout in
      let style = activityStyle(workout.title)
      let distance =
        workout.km.map { " · " + $0.formatted(.number.precision(.fractionLength(0...2))) + " km" }
        ?? ""
      summary(
        workout.title, style.symbol, style.color,
        durationText(Int(workout.duration / 60)) + distance)
    }
    ForEach(logs) { log in
      DisclosureGroup("Logged sets") {
        Text(log.item.body).frame(maxWidth: .infinity, alignment: .leading).font(TypeStyle.detail)
          .foregroundStyle(Ink.secondary).padding(.vertical, 6)
      }
    }
    if events.isEmpty && logs.isEmpty && workouts.isEmpty && !layers.contains(.sleep) {
      emptyNote
    }
  }

  @ViewBuilder private var overview: some View {
    let activities = layers.contains(.activity)
    let plans = layers.contains(.plans)
    let sleep = layers.contains(.sleep)
    if activities {
      ForEach(device.activities.keys.sorted(), id: \.self) { name in
        if let total = device.activities[name] {
          let style = activityStyle(name)
          let amount =
            total.km > 0
            ? total.km.formatted(.number.precision(.fractionLength(0...2))) + " km"
            : durationText(Int(total.seconds / 60))
          summary(name, style.symbol, style.color, "\(total.count) · " + amount)
        }
      }
      if !index.exercises.isEmpty {
        Text("Logged sets").font(TypeStyle.headline).padding(.top, 6)
        ForEach(
          index.exercises.keys.sorted(by: { ($0.name, $0.unit) < ($1.name, $1.unit) }), id: \.self
        ) { measure in
          ExerciseTrend(
            measure: measure, days: index.exercises[measure] ?? [:], select: { select($0) })
        }
      }
    }
    if sleep && !device.nights.isEmpty {
      let count = device.nights.count
      summary(
        "Average sleep · \(count) nights", "moon.fill", Ink.Data.sleep,
        durationText(device.nights.values.reduce(0, +) / count))
      Text("Sleep bars show time asleep before each day. Missing nights are excluded.")
        .font(TypeStyle.caption).foregroundStyle(.secondary)
    }
    if plans {
      ForEach(index.events) { entry in PlanRow(entry: entry, showDate: true) }
    }
    if (!plans || index.events.isEmpty)
      && (!activities || (index.logDays == 0 && device.workouts.isEmpty))
      && (!sleep || device.nights.isEmpty)
    {
      emptyNote
    }
  }

  @ViewBuilder private var emptyNote: some View {
    if !loading && !reading && serverNote.isEmpty && healthNote.isEmpty {
      if layers.isEmpty {
        Text("Choose a layer to see its dates.")
      } else if layers != [.sleep] {
        Text(selected == nil ? "No entries this month." : "No entries on this day.")
      }
    }
  }
  private func summary(_ title: String, _ symbol: String, _ color: Color, _ detail: String)
    -> some View
  {
    HStack(spacing: 12) {
      Image(systemName: symbol).glyph(18).foregroundStyle(color).frame(width: 24)
      Text(title).font(TypeStyle.label)
      Spacer()
      Text(detail).font(.subheadline.monospacedDigit()).foregroundStyle(Ink.secondary)
    }.frame(minHeight: 32)
  }
}

private struct PlanRow: View {
  let entry: CalendarEntry
  let showDate: Bool
  var body: some View {
    if entry.item.meta?.uid != nil {
      CalendarLink(item: entry.item) { detail }
    } else {
      detail
    }
  }
  private var detail: some View {
    HStack(spacing: 13) {
      Image(systemName: entry.tentative ? "circle.dashed" : "calendar")
        .glyph(18).foregroundStyle(Ink.Data.plans).frame(width: 22)
      VStack(alignment: .leading, spacing: 4) {
        Text(entry.item.title).font(TypeStyle.label)
        let prefix = showDate ? entry.start.formatted(.dateTime.day().month()) + " · " : ""
        Text(prefix + entry.time + (entry.tentative ? " · Tentative" : ""))
          .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        if !entry.location.isEmpty {
          Text(entry.location).font(TypeStyle.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        if let change = entry.item.meta?.change {
          Label(change, systemImage: "calendar.badge.clock").font(TypeStyle.caption)
            .foregroundStyle(
              Ink.Data.plans)
        }
      }
      Spacer()
      if entry.item.meta?.uid != nil {
        Image(systemName: "chevron.right").glyph(11).foregroundStyle(.tertiary)
      }
    }.multilineTextAlignment(.leading).frame(minHeight: 48).contentShape(Rectangle())
  }
}

private struct ExerciseTrend: View {
  let measure: SetMeasure
  let days: [Date: SetDay]
  let select: (Date) -> Void
  @State private var best = false
  var body: some View {
    DisclosureGroup {
      let peak = days.values.map { best ? $0.best : $0.total }.max() ?? 1
      Picker("Measure", selection: $best) {
        Text("Daily total").tag(false)
        Text("Best set").tag(true)
      }.pickerStyle(.segmented).padding(.vertical, 8)
      ForEach(days.keys.sorted(), id: \.self) { day in
        if let amount = days[day] {
          let value = best ? amount.best : amount.total
          Button {
            select(day)
          } label: {
            HStack {
              Text(day.formatted(.dateTime.day().month())).frame(minWidth: 60, alignment: .leading)
              GeometryReader { geo in
                Capsule().fill(Ink.Data.strength).frame(
                  width: geo.size.width * value / max(peak, 0.001))
              }.frame(height: 7)
              Text(value.formatted() + " " + measure.unit).monospacedDigit()
            }.font(TypeStyle.detail).frame(minHeight: Measure.hit).contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
      }
    } label: {
      HStack(spacing: 12) {
        Image(systemName: "dumbbell").glyph(17).foregroundStyle(Ink.Data.strength).frame(width: 24)
        Text(measure.name)
        Spacer()
        let n = days.values.reduce(0) { $0 + $1.count }
        Text(n == 1 ? "1 set" : "\(n) sets").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }.frame(minHeight: 38)
    }
  }
}

private struct DayMarker: View {
  let number: Int
  let today, picked, event, confirmed: Bool
  let sports: [String]
  let night: Int?

  var body: some View {
    let fill = sports.first.map { activityStyle($0).color } ?? Ink.quietControl
    let text = sports.isEmpty ? (event || picked ? Ink.primary : Ink.secondary) : Ink.canvas
    ZStack {
      Circle().fill(fill).frame(width: 33, height: 33)
      if let other = sports.first(where: { $0 != sports.first }) {
        Circle().fill(activityStyle(other).color).frame(width: 12, height: 12)
          .overlay(Circle().stroke(.black, lineWidth: 2)).offset(x: 12, y: 11)
      }
      if event {
        let stroke = StrokeStyle(lineWidth: 1.7, dash: confirmed ? [] : [3, 3])
        Circle().stroke(Ink.Data.plans, style: stroke).frame(width: 34, height: 34)
      }
      if picked { Circle().stroke(.white, lineWidth: 1.5).frame(width: 39, height: 39) }
      Text(String(number)).font(.system(size: 15, weight: .medium))
        .foregroundStyle(text).underline(today)
      if let night {
        Capsule().fill(Ink.Data.sleep).frame(width: min(31, CGFloat(night) / 18), height: 3).offset(
          y: 22)
      }
    }.frame(maxWidth: .infinity, minHeight: Measure.hit).contentShape(Rectangle())
  }
}
