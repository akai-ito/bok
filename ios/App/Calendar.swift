import ActivityKit
import HealthKit
import SwiftUI

extension Date {
  var dayID: String {
    let c = Calendar.current.dateComponents([.year, .month, .day], from: self)
    return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
  }
}
enum DeviceHealth {
  static let store = HKHealthStore()
  static let sleep = HKCategoryType(.sleepAnalysis)
  static func read(from start: Date, to end: Date) async throws -> [Item] {
    guard HKHealthStore.isHealthDataAvailable() else {
      throw Failure("Health access needs a compatible device.")
    }
    try await store.requestAuthorization(toShare: [], read: [HKObjectType.workoutType(), sleep])
    let range = HKQuery.predicateForSamples(withStart: start, end: end)
    let workouts = try await HKSampleQueryDescriptor(
      predicates: [.workout(range)], sortDescriptors: []
    ).result(for: store)
    var rows = workouts.map { w in
      let title =
        switch w.workoutActivityType {
        case .running: "Run"
        case .walking: "Walk"
        case .hiking: "Hike"
        case .functionalStrengthTraining: "Functional training"
        case .traditionalStrengthTraining: "Strength training"
        case .yoga: "Yoga"
        case .swimming: "Swim"
        case .cycling: "Ride"
        default: "Workout"
        }
      let km = w.totalDistance?.doubleValue(for: .meterUnit(with: .kilo))
      let distance =
        km.map { " · " + $0.formatted(.number.precision(.fractionLength(1))) + " km" } ?? ""
      return Item(
        id: w.uuid.uuidString, kind: "workout", title: title,
        body: "\(Int(w.duration/60)) min" + distance, date: w.startDate.dayID, source: "Health")
    }
    let samples = try await HKSampleQueryDescriptor(
      predicates: [.categorySample(type: sleep, predicate: range)],
      sortDescriptors: [SortDescriptor(\.startDate)]
    ).result(for: store)
    var intervals: [DateInterval] = []
    let asleep = Set(
      [HKCategoryValueSleepAnalysis.asleepUnspecified, .asleepREM, .asleepCore, .asleepDeep].map(
        \.rawValue))
    for s in samples where asleep.contains(s.value) {
      if let last = intervals.last, s.startDate <= last.end {
        intervals[intervals.count - 1] = DateInterval(
          start: last.start, end: max(last.end, s.endDate))
      } else {
        intervals.append(DateInterval(start: s.startDate, end: s.endDate))
      }
    }
    var nights: [String: TimeInterval] = [:]
    for interval in intervals {
      let day = Calendar.current.date(byAdding: .hour, value: 6, to: interval.end)!.dayID
      nights[day, default: 0] += interval.duration
    }
    for (key, duration) in nights {
      let minutes = Int(duration / 60)
      rows.append(
        Item(
          id: "sleep" + key, kind: "sleep", title: "Sleep",
          body: "\(minutes/60) h \(minutes%60) min", date: key, source: "Health"))
    }
    return rows
  }
}
struct CalendarPage: View {
  @Environment(Session.self) var m
  let health: Bool
  @State private var selected = Date()
  @State private var layers = Set<String>()
  @State private var rows: [Item] = []
  @State private var note = ""
  @AppStorage("useHealth") private var useHealth = false
  private let cal = Calendar.current
  var month: DateInterval { cal.dateInterval(of: .month, for: selected)! }
  var days: [Date] {
    let start = month.start
    let offset = (cal.component(.weekday, from: start) - cal.firstWeekday + 7) % 7
    return (-offset..<(cal.range(of: .day, in: .month, for: start)!.count)).map {
      cal.date(byAdding: .day, value: $0, to: start)!
    }
  }
  let kinds = ["event", "workout", "sleep"]
  func tint(_ kind: String) -> Color {
    kind == "event" ? Color(0x8ebdff) : kind == "sleep" ? Color(0xb6a1fa) : sea
  }
  func move(_ amount: Int) {
    withAnimation { selected = cal.date(byAdding: .month, value: amount, to: selected)! }
  }
  func records(_ day: Date) -> [Item] {
    rows.filter { r in
      guard layers.contains(r.kind) else { return false }
      let date = String(r.date.prefix(10))
      return date == day.dayID
        || (date < day.dayID && (r.meta?.end ?? "") > day.dayID + "T00:00:00")
    }
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        HStack {
          Text(selected.formatted(.dateTime.month(.wide).year())).font(.title2.weight(.medium))
          Spacer()
          Button {
            move(-1)
          } label: {
            Image(systemName: "chevron.left").frame(width: 34, height: 44)
          }.accessibilityLabel("Previous month")
          Button("Today") { selected = .now }
          Button {
            move(1)
          } label: {
            Image(systemName: "chevron.right").frame(width: 34, height: 44)
          }.accessibilityLabel("Next month")
        }
        HStack {
          ForEach(kinds, id: \.self) { kind in
            Button {
              if !layers.insert(kind).inserted { layers.remove(kind) }
            } label: {
              HStack(spacing: 6) {
                Circle().fill(tint(kind)).frame(width: 6, height: 6)
                Text(kind == "event" ? "Plans" : kind == "sleep" ? "Sleep" : "Exercise")
              }.font(.subheadline).padding(.horizontal, 12).frame(height: 34)
                .background(.white.opacity(layers.contains(kind) ? 0.15 : 0.04), in: Capsule())
                .foregroundStyle(layers.contains(kind) ? .white : Ink.secondary)
            }
          }
        }
        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: 7), spacing: 5
        ) {
          ForEach(0..<7, id: \.self) { n in
            Text(cal.veryShortStandaloneWeekdaySymbols[(cal.firstWeekday - 1 + n) % 7]).font(
              .caption
            ).foregroundStyle(.secondary)
          }
          ForEach(days, id: \.self) { day in
            Button {
              selected = day
            } label: {
              VStack(spacing: 5) {
                Text("\(cal.component(.day,from:day))").font(.body.monospacedDigit())
                HStack(spacing: 3) {
                  ForEach(kinds, id: \.self) { kind in
                    if records(day).contains(where: { $0.kind == kind }) {
                      Circle().fill(tint(kind)).frame(width: 5, height: 5)
                    }
                  }
                }.frame(height: 6)
              }.frame(width: 43, height: 46).background(
                .white.opacity(cal.isDate(selected, inSameDayAs: day) ? 0.18 : 0),
                in: .rect(cornerRadius: 15))
            }.opacity(month.contains(day) ? 1 : 0).disabled(!month.contains(day))
          }
        }.sensoryFeedback(.selection, trigger: selected)
        HStack {
          Text(selected.formatted(.dateTime.weekday(.wide).month().day())).font(.headline)
          Spacer()
          if health {
            Button("Log sets") {
              m.trainingDate = selected
              m.sheet = .workout
            }.font(.subheadline)
          }
        }
        if health {
          Toggle("Read workouts and sleep from Health", isOn: $useHealth).font(.subheadline).tint(
            sea)
          if layers.contains("sleep") {
            Text("Sleep uses a 6 pm cutoff and is grouped by the following day.").font(.footnote)
              .foregroundStyle(.secondary)
          }
        }
        if !note.isEmpty { Text(note).foregroundStyle(.orange) }
        if records(selected).isEmpty {
          Text("No entries in these layers.").foregroundStyle(.secondary)
        }
        ForEach(records(selected)) { item in
          let details = VStack(alignment: .leading, spacing: 7) {
            Text(item.title).font(.headline).foregroundStyle(tint(item.kind))
            Text(item.body).foregroundStyle(Ink.secondary)
            Text(item.source).font(.caption).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading).padding(16).tile()
          if item.kind == "event" {
            CalendarLink(item: item) {
              details.overlay(alignment: .trailing) { Image(systemName: "chevron.right").padding() }
            }
          } else {
            details
          }
        }
      }.padding(.horizontal, 20).padding(.top, 65).padding(.bottom, 100)
    }.onAppear { layers = health ? ["workout"] : ["event"] }
      .task(id: month.start.dayID + String(useHealth) + String(m.dailyRefresh)) {
        var next: [Item] = []
        note = ""
        if let connection = m.connection {
          do {
            next = try await connection.fetch(
              "calendar", params: ["start": month.start.dayID, "end": month.end.dayID])
          } catch { if !Task.isCancelled { note = error.localizedDescription } }
        }
        if useHealth {
          do {
            next += try await DeviceHealth.read(
              from: month.start.addingTimeInterval(-86400), to: month.end)
          } catch { if !Task.isCancelled { note = error.localizedDescription } }
        }
        if !Task.isCancelled { rows = next }
      }
  }
}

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
  @AppStorage("training.inprogress") private var pending = Data()
  struct Progress: Codable {
    let started, day, last: Date
    let sets: [Entry]
    let rounds: Int
  }
  @State private var name = ""
  @State private var amount = 10
  @State private var unit = "reps"
  @State private var weight = ""
  @State private var note = ""
  @State private var saving = false
  @State private var started = Date()
  @State private var rounds = 1
  var body: some View {
    @Bindable var m = m
    Form {
      DatePicker("Training", selection: $m.trainingDate, displayedComponents: .date)
      Section("Set") {
        TextField("Exercise name", text: $name)
        Picker("Unit", selection: $unit) { ForEach(["reps", "sec", "m"], id: \.self) { Text($0) } }
          .pickerStyle(.segmented)
        Stepper("\(amount) \(unit)", value: $amount, in: 1...10000)
        TextField("Weight, kg (optional)", text: $weight).keyboardType(.decimalPad)
        Button("Log set") {
          lastSet = Date()
          sets.append(
            Entry(exercise: name, amount: Double(amount), unit: unit, weight: Double(weight)))
        }.disabled(
          name.trimmingCharacters(in: .whitespaces).isEmpty
            || (!weight.isEmpty && Double(weight) == nil))
      }
      if !sets.isEmpty {
        Section("Round") {
          ForEach(sets) { entry in
            LabeledContent(entry.exercise, value: "\(Int(entry.amount)) \(entry.unit)")
          }
          .onDelete { sets.remove(atOffsets: $0) }
          Stepper("\(rounds) rounds", value: $rounds, in: 1...30)
        }
        Button("Save training") { Task { await save() } }.disabled(saving)
        Button("Discard session", role: .destructive) { reset() }.disabled(saving)
      }
      Text(
        note.isEmpty ? "This records sets in Parallax. Your Watch workout stays separate." : note
      ).foregroundStyle(.secondary)
    }.disabled(saving).interactiveDismissDisabled(saving).scrollContentBackground(.hidden)
      .sensoryFeedback(.impact(weight: .light), trigger: sets.count)
      .onAppear {
        if let old = try? JSONDecoder().decode(Progress.self, from: pending) {
          sets = old.sets
          started = old.started
          rounds = old.rounds
          lastSet = old.last
          m.trainingDate = old.day
          name = old.sets.last?.exercise ?? ""
        }
      }
      .onChange(of: sets) { _, _ in persist() }
      .onChange(of: rounds) { _, _ in persist() }
      .onChange(of: m.trainingDate) { _, _ in persist() }
  }
  func persist() {
    guard !sets.isEmpty else {
      reset()
      return
    }
    do {
      pending = try JSONEncoder().encode(
        Progress(started: started, day: m.trainingDate, last: lastSet, sets: sets, rounds: rounds))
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
    finishLive()
  }
  func save() async {
    guard let c = m.connection else {
      note = "Connect your server first."
      return
    }
    guard !saving else { return }
    let snapshot = pending
    saving = true
    defer { saving = false }
    do {
      struct Payload: Encodable {
        let name: String
        let day: String
        let duration: Double
        let sets: [Entry]
      }
      let data = try JSONEncoder().encode(
        Payload(
          name: "Strength", day: m.trainingDate.dayID, duration: Date().timeIntervalSince(started),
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
