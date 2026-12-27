import ActivityKit
import SwiftUI

struct Training: View {
  @Environment(Session.self) var m
  @AppStorage("training.inprogress") private var pending = Data()
  @AppStorage("useHealth") private var useHealth = false
  struct Entry: Codable, Identifiable, Equatable {
    var id = UUID()
    let exercise: String
    let amount: Double
    let unit: String
    let weight: Double?
    var round: Int?
  }
  struct Progress: Codable {
    var started = Date(), day = Date(), last = Date()
    var sets: [Entry] = []
    var rounds = 1
    var server: String?
    var id: UUID? = UUID()
    var exercises: [String]?
    var pauses: [DateInterval]?
    var paused: Date?
    var ended: Date?
    var writeHealth: Bool?
    var savedSets: Bool?
    var timeOffset: TimeInterval { (pauses ?? []).reduce(0) { $0 + $1.duration } }
    var elapsedStart: Date { started.addingTimeInterval(timeOffset) }
  }
  private struct Slot: Identifiable {
    let name: String
    let round: Int
    var id: String { "\(name) \(round)" }
  }
  @State private var session = Progress()
  @State private var slot: Slot?
  @State private var picking = false
  @State private var replacing = false
  @State private var library = UserDefaults.standard.stringArray(forKey: "training.library") ?? []
  @State private var routine = UserDefaults.standard.stringArray(forKey: "training.routine") ?? []
  @State private var note = ""
  @State private var blocked = ""
  @State private var saving = false
  @State private var loaded = false
  @State private var discard = false
  @State private var ending = false
  private var exercises: [String] { session.exercises ?? [] }
  private var current: [Entry] { session.sets.filter { $0.round == session.rounds } }
  private var previous: [Entry] { session.sets.filter { $0.round == session.rounds - 1 } }
  private var canWrite: Bool {
    useHealth && Calendar.current.isDate(session.started, inSameDayAs: session.day)
  }
  private func entry(_ name: String, _ round: Int) -> Entry? {
    session.sets.first { $0.exercise == name && $0.round == round }
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        if !blocked.isEmpty {
          Text(blocked).foregroundStyle(Ink.warning)
        } else if loaded {
          timer
          if !note.isEmpty { Text(note).font(TypeStyle.detail).foregroundStyle(Ink.warning) }
          if session.ended != nil {
            Text(
              session.savedSets == true
                ? "Sets saved in Bok. Apple Health is pending."
                : "Session ended. Your sets are held on this phone until saving completes.")
            Button("Retry save") { Task { await save() } }.buttonStyle(.glassProminent)
          } else {
            if exercises.isEmpty {
              if !routine.isEmpty {
                Button {
                  session.exercises = routine
                  persist()
                } label: {
                  VStack(spacing: Measure.gap) {
                    Label("Use saved routine", systemImage: "arrow.clockwise").font(
                      TypeStyle.headline)
                    Text(routine.joined(separator: " · ")).font(TypeStyle.detail).foregroundStyle(
                      Ink.secondary)
                  }.padding(Measure.content).frame(maxWidth: .infinity)
                    .background(Ink.quietControl, in: .rect(cornerRadius: Measure.cardRadius))
                }.buttonStyle(.plain)
              }
            } else {
              SetGrid(
                exercises: exercises, rounds: session.rounds,
                value: { n, r in
                  entry(n, r).map {
                    $0.amount.formatted() + ($0.unit == "reps" ? "" : " " + $0.unit)
                  }
                }, select: { name, round in slot = Slot(name: name, round: round) })
            }
            HStack {
              Button("Add exercise", systemImage: "plus") { picking = true }
                .frame(minHeight: Measure.hit)
              Spacer()
              if !exercises.isEmpty {
                if routine == exercises {
                  Label("Routine saved", systemImage: "checkmark").foregroundStyle(Ink.secondary)
                } else {
                  Button(routine.isEmpty ? "Save routine" : "Update routine") {
                    if routine.isEmpty { saveRoutine() } else { replacing = true }
                  }.frame(minHeight: Measure.hit)
                }
              }
            }.font(TypeStyle.detail)
              .confirmationDialog(
                "Replace your saved routine?", isPresented: $replacing, titleVisibility: .visible
              ) {
                Button("Replace routine") { saveRoutine() }
              } message: {
                Text("Only the exercise list changes. Your past sets stay in training history.")
              }
            if session.sets.count >= 1000 {
              Text("This session has reached 1,000 sets. End it before recording more.")
                .foregroundStyle(Ink.warning)
            } else if !current.isEmpty {
              Button {
                session.rounds += 1
                persist()
              } label: {
                Text("Finish round \(session.rounds)").frame(maxWidth: .infinity, minHeight: 40)
              }.buttonStyle(.glassProminent).tint(Ink.primary).foregroundStyle(Ink.canvas)
            } else if !previous.isEmpty {
              Button("Copy round \(session.rounds - 1) into round \(session.rounds)") {
                let copy = previous.map { item in
                  var next = item
                  next.id = UUID()
                  next.round = session.rounds
                  return next
                }
                session.sets += copy
                session.last = session.paused ?? .now
                persist()
              }.buttonStyle(.glass).disabled(session.sets.count + previous.count > 1000)
              Text("Logs the same exercises, amounts and weights as completed sets in this round.")
                .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            }
            HStack {
              Button(
                session.paused == nil ? "Pause" : "Resume",
                systemImage: session.paused == nil ? "pause.fill" : "play.fill"
              ) {
                if let pause = session.paused {
                  let now = Date()
                  session.pauses =
                    (session.pauses ?? []) + [DateInterval(start: pause, end: max(pause, now))]
                  session.last = session.last.addingTimeInterval(
                    max(0, now.timeIntervalSince(pause)))
                  session.paused = nil
                } else {
                  session.paused = .now
                }
                persist()
              }.buttonStyle(.glass)
              Spacer()
              Button("End workout") { ending = true }.buttonStyle(.glass).disabled(
                session.sets.isEmpty)
            }
            if canWrite {
              Toggle(
                "Save workout to Apple Health",
                isOn: Binding(
                  get: { session.writeHealth == true },
                  set: {
                    session.writeHealth = $0
                    persist()
                  })
              ).font(TypeStyle.detail).tint(Ink.Data.running)
            }
            Text(
              canWrite
                ? "Sets and reps go to Bok. Turn off Health saving if your Watch is recording this workout."
                : "Sets and reps go to your Bok server."
            ).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          }
          Button("Discard session", role: .destructive) { discard = true }.frame(minHeight: 44)
        }
      }.padding(Measure.gutter)
    }.disabled(saving).interactiveDismissDisabled(saving)
      .navigationTitle("Bodyweight")
      .onAppear { if !loaded && blocked.isEmpty { restore() } }
      .sensoryFeedback(Feedback.record, trigger: session.sets.count)
      .sheet(isPresented: $picking) {
        MovementPicker(
          exercises: exercises, library: library, recorded: Set(session.sets.map(\.exercise)),
          routine: routine,
          toggle: { name in
            if exercises.contains(name) {
              guard !session.sets.contains(where: { $0.exercise == name }) else { return }
              session.exercises?.removeAll { $0 == name }
            } else {
              session.exercises?.append(name)
              remember(name)
            }
            persist()
          },
          forget: { name in
            library.removeAll { $0 == name }
            UserDefaults.standard.set(library, forKey: "training.library")
          })
      }
      .sheet(item: $slot) { place in
        let existing = entry(place.name, place.round)
        SetEditor(
          name: place.name, round: place.round, existing: existing,
          suggestion: session.sets.last { $0.exercise == place.name }
        ) { new in
          if existing == nil && session.sets.count >= 1000 {
            slot = nil
            return
          }
          if let existing { session.sets.removeAll { $0.id == existing.id } }
          if let new {
            remember(new.exercise)
            session.sets.append(new)
            if existing == nil { session.last = session.paused ?? .now }
          }
          slot = nil
          persist()
        }
      }
      .confirmationDialog("Discard session?", isPresented: $discard, titleVisibility: .visible) {
        Button("Discard", role: .destructive) { clear() }
      }
      .confirmationDialog("Finish training?", isPresented: $ending, titleVisibility: .visible) {
        Button(
          session.writeHealth == true && canWrite ? "Save to Bok and Apple Health" : "Save to Bok"
        ) {
          session.ended = max(session.started.addingTimeInterval(1), session.paused ?? .now)
          session.writeHealth = canWrite && session.writeHealth == true
          persist()
          Task { await save() }
        }
      }
  }
  private var timer: some View {
    VStack(spacing: 4) {
      if let stop = session.ended ?? session.paused {
        let n = max(0, Int(stop.timeIntervalSince(session.elapsedStart)))
        Text(String(format: "%02d:%02d", n / 60, n % 60)).font(.largeTitle.monospacedDigit())
        Text(session.ended == nil ? "Paused" : "Finished").foregroundStyle(Ink.secondary)
      } else {
        Text(session.elapsedStart, style: .timer).font(
          .system(.largeTitle, design: .rounded).monospacedDigit()
        ).multilineTextAlignment(.center)
        if !session.sets.isEmpty {
          Text("Since last set · \(session.last,style:.timer)").foregroundStyle(Ink.Data.lifting)
            .monospacedDigit()
        }
      }
      Text("\(session.sets.count) sets").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
    }
  }
  private func saveRoutine() {
    routine = exercises
    UserDefaults.standard.set(routine, forKey: "training.routine")
  }
  private func remember(_ name: String) {
    guard !library.contains(name) else { return }
    library.append(name)
    UserDefaults.standard.set(library, forKey: "training.library")
  }
  private func restore() {
    do {
      if pending.isEmpty {
        session = Progress(
          server: m.connection?.address, exercises: [],
          writeHealth: useHealth)
      } else {
        var old = try JSONDecoder().decode(Progress.self, from: pending)
        if let server = old.server, server != m.connection?.address {
          blocked = "Reconnect to the server where you started training."
          return
        }
        old.id = old.id ?? UUID()
        // Previous logs stored one template and a repeat count.
        if old.exercises == nil {
          let template = old.sets
          old.exercises = template.reduce(into: []) {
            if !$0.contains($1.exercise) { $0.append($1.exercise) }
          }
          old.sets = []
          var counts: [String: Int] = [:]
          for _ in 0..<old.rounds {
            for var set in template {
              counts[set.exercise, default: 0] += 1
              set.id = UUID()
              set.round = counts[set.exercise]
              old.sets.append(set)
            }
          }
          old.rounds = counts.values.max() ?? 1
          old.writeHealth = false
        }
        session = old
        for entry in old.sets { remember(entry.exercise) }
      }
      loaded = true
      persist()
    } catch { blocked = "The unfinished session couldn’t be read. It has been preserved." }
  }
  private func persist() {
    do {
      pending = try JSONEncoder().encode(session)
      if session.ended != nil {
        finishLive()
        return
      }
      guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
      let content = ActivityContent(
        state: TrainingActivity.ContentState(
          sets: session.sets.count, lastSet: session.last, elapsedStart: session.elapsedStart,
          paused: session.paused), staleDate: Date().addingTimeInterval(7200))
      if Activity<TrainingActivity>.activities.isEmpty {
        _ = try Activity.request(
          attributes: TrainingActivity(start: session.started), content: content, pushType: nil)
      } else {
        Task { for a in Activity<TrainingActivity>.activities { await a.update(content) } }
      }
    } catch { note = error.localizedDescription }
  }
  private func finishLive() {
    let start = session.started
    Task { await Self.endLive(started: start) }
  }
  private nonisolated static func endLive(started: Date) async {
    for a in Activity<TrainingActivity>.activities
    where abs(a.attributes.start.timeIntervalSince(started)) < 1 {
      await a.end(nil, dismissalPolicy: .immediate)
    }
  }
  private func clear() {
    pending = Data()
    finishLive()
    m.sheet = nil
  }
  private func save() async {
    guard let connection = m.connection else {
      note = "Connect your Bok server to save."
      return
    }
    guard !saving, let id = session.id, let end = session.ended else { return }
    saving = true
    defer { saving = false }
    do {
      if session.savedSets != true {
        struct Payload: Encodable {
          let id: UUID
          let name, day: String
          let duration: Double
          let sets: [Entry]
        }
        let payload = Payload(
          id: id, name: "Strength", day: session.day.dayID,
          duration: max(0, end.timeIntervalSince(session.elapsedStart).rounded()),
          sets: session.sets)
        let _: Item = try await connection.fetch(
          "workouts", method: "POST", json: try JSONEncoder().encode(payload))
        session.savedSets = true
        persist()
      }
      if session.writeHealth == true {
        try await DeviceHealth.shared.saveTraining(
          id: id, start: session.started, end: end, pauses: session.pauses ?? [])
      }
      m.dailyRefresh += 1
      clear()
    } catch { note = error.localizedDescription }
  }
}

private struct MovementPicker: View {
  @Environment(\.dismiss) private var dismiss
  let exercises, library: [String]
  let recorded: Set<String>
  let routine: [String]
  let toggle, forget: (String) -> Void
  @State private var custom = ""
  @FocusState private var editing: Bool
  private let suggestions = [
    "Push-ups", "Squats", "Pull-ups", "Dips", "Calf raises", "Single-leg calf raises",
    "Leg raises", "Lunges", "Chin-ups", "Incline push-ups", "Decline push-ups", "Diamond push-ups",
  ]
  private var name: String {
    custom.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
  private func matches(_ a: String, _ b: String) -> Bool {
    a.caseInsensitiveCompare(b) == .orderedSame
  }
  private var known: [String] {
    library + exercises.filter { !library.contains($0) }
  }
  private var choice: String {
    (known + suggestions).first { matches(name, $0) } ?? name
  }
  private var valid: Bool {
    (1...100).contains(name.unicodeScalars.count) && !exercises.contains(choice)
  }
  private func add() {
    guard valid else { return }
    toggle(choice)
    custom = ""
    editing = false
  }
  var body: some View {
    NavigationStack {
      List {
        HStack {
          TextField("Exercise name", text: $custom).focused($editing).onSubmit(add)
          Button("Add", action: add).disabled(!valid).buttonStyle(.borderless)
            .frame(minWidth: Measure.hit, minHeight: Measure.hit)
        }
        if !known.isEmpty {
          Section("My exercises") {
            ForEach(known, id: \.self) { name in
              row(name).swipeActions {
                if !exercises.contains(name) && !routine.contains(name) {
                  Button("Forget", role: .destructive) { forget(name) }
                }
              }
            }
          }
        }
        Section("More exercises") {
          ForEach(suggestions.filter { item in !known.contains { matches($0, item) } }, id: \.self)
          { name in row(name) }
        }
      }.navigationTitle("Exercises").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
  }
  private func row(_ name: String) -> some View {
    Button {
      toggle(name)
    } label: {
      HStack {
        Text(name)
        Spacer()
        if exercises.contains(name) {
          Image(systemName: "checkmark").foregroundStyle(Ink.Data.lifting)
        }
      }.frame(minHeight: Measure.hit).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(name)
      .accessibilityAddTraits(exercises.contains(name) ? .isSelected : [])
      .disabled(recorded.contains(name))
  }
}

private struct SetEditor: View {
  let round: Int
  let existing: Training.Entry?
  let save: (Training.Entry?) -> Void
  let name: String
  @State private var count: Int
  @State private var unit: String
  @State private var weight: String
  init(
    name: String, round: Int, existing: Training.Entry?, suggestion: Training.Entry?,
    save: @escaping (Training.Entry?) -> Void
  ) {
    self.round = round
    self.existing = existing
    self.name = name
    self.save = save
    let item = existing ?? suggestion
    _count = State(initialValue: item.map { Int($0.amount) } ?? 10)
    _unit = State(initialValue: item?.unit ?? "reps")
    _weight = State(initialValue: item?.weight.map { String($0) } ?? "")
  }
  private var kg: Double? { Double(weight.replacingOccurrences(of: ",", with: ".")) }
  private var valid: Bool {
    (1...100).contains(name.unicodeScalars.count)
      && (1...10000).contains(count)
      && (weight.isEmpty || (kg.map { $0.isFinite && (0...5000).contains($0) } ?? false))
  }
  var body: some View {
    ScrollView {
      VStack(spacing: 20) {
        Text(name).font(TypeStyle.title)
        Text("Round \(round) · \(unit)").foregroundStyle(Ink.secondary)
        HStack {
          Button("One fewer", systemImage: "minus") { count -= 1 }.disabled(count <= 1)
          TextField("Amount", value: $count, format: .number.grouping(.never)).keyboardType(
            .numberPad
          ).multilineTextAlignment(.center).font(.largeTitle.monospacedDigit())
          Button("One more", systemImage: "plus") { count += 1 }.disabled(count >= 10000)
        }.labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large)
        Button {
          save(.init(exercise: name, amount: Double(count), unit: unit, weight: kg, round: round))
        } label: {
          Text(existing == nil ? "Log set" : "Save changes").frame(
            maxWidth: .infinity, minHeight: 38)
        }.buttonStyle(.glassProminent).tint(Ink.primary).foregroundStyle(Ink.canvas).disabled(
          !valid)
        DisclosureGroup("Unit and weight") {
          Picker("Unit", selection: $unit) {
            Text("Reps").tag("reps")
            Text("Seconds").tag("sec")
            Text("Metres").tag("m")
          }.pickerStyle(.segmented)
          TextField("Weight, kg (optional)", text: $weight).keyboardType(.decimalPad)
            .textFieldStyle(.roundedBorder)
        }
        if existing != nil { Button("Remove set", role: .destructive) { save(nil) } }
      }.padding(24)
    }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
  }
}
