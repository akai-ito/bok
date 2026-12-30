import ParallaxLogic
import SwiftUI

private struct HealthLine: View {
  let title, note, value: String
  let symbol: String
  let color: Color
  let action: () -> Void
  @Environment(\.dynamicTypeSize) private var size
  var body: some View {
    Button(action: action) {
      HStack(spacing: 9) {
        Image(systemName: symbol).foregroundStyle(color).frame(width: 20)
        let layout =
          size.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 6))
        layout {
          VStack(alignment: .leading, spacing: 3) {
            Text(title).font(TypeStyle.filter)
            if !note.isEmpty { Text(note).font(TypeStyle.caption).foregroundStyle(Ink.secondary) }
          }.frame(maxWidth: .infinity, alignment: .leading)
          Text(value).font(TypeStyle.detail).monospacedDigit()
        }
        Image(systemName: "chevron.right").glyph(11).foregroundStyle(.tertiary)
      }.padding(.vertical, 7).frame(minHeight: 52).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}

private struct SessionLine: View {
  let day: Date
  let event: HealthDay.Activity
  var fullDate = false
  let open: (HealthRoute) -> Void
  var body: some View {
    let start = event.start?.formatted(date: .omitted, time: .shortened)
    let note = [
      fullDate ? day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) : nil,
      start,
    ].compactMap { $0 }.joined(separator: " · ")
    switch event {
    case .meditation:
      HealthLine(
        title: event.name, note: note, value: healthDuration(event.seconds),
        symbol: "figure.mind.and.body", color: event.color
      ) { open(.activity(day, event.id)) }
    case .workout(let move):
      let distance =
        move.km.map { $0.formatted(.number.precision(.fractionLength(1))) + " km · " } ?? ""
      HealthLine(
        title: move.activities.joined(separator: " + "), note: note,
        value: distance + healthDuration(event.seconds), symbol: move.symbol, color: event.color
      ) { open(.activity(day, event.id)) }
    }
  }
}

struct HealthJournal: View {
  let day: HealthDay
  let useHealth: Bool
  var except: HealthRoute? = nil
  let open: (HealthRoute) -> Void
  var body: some View {
    let items = day.activities.filter { except != .activity(day.id, $0.id) }
    let showNight = useHealth && except != .night(day.id)
    if showNight || !items.isEmpty {
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Text(
            except == nil
              ? day.id.formatted(.dateTime.weekday(.wide).day().month(.wide)) : "Same day"
          ).font(TypeStyle.headline)
          if except == nil && !day.training.isEmpty {
            Spacer()
            Text(healthDuration(day.seconds) + " training").font(TypeStyle.caption).foregroundStyle(
              Ink.secondary)
          }
        }
        VStack(spacing: 0) {
          if showNight {
            HealthLine(
              title: "Sleep",
              note: day.sleepSummary ?? (day.slept == 0 ? "Included in average" : "No reading"),
              value: healthDuration(day.slept), symbol: "moon.fill", color: Ink.Data.sleep
            ) { open(.night(day.id)) }
          }
          ForEach(items) { item in
            if showNight || items.first?.id != item.id { Divider() }
            SessionLine(day: day.id, event: item, open: open)
          }
        }.healthCard()
      }
    } else if except == nil {
      Text("No logged sets on this day.").foregroundStyle(Ink.secondary)
    }
    if except == nil && useHealth {
      let walks = day.moves.filter { $0.name == "Walking" }
      if day.steps != nil || day.km != nil || day.pulse != nil || day.cardio != nil
        || !walks.isEmpty
      {
        DisclosureGroup("Daily readings") {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(walks) { walk in
              SessionLine(day: day.id, event: .workout(walk), open: open)
            }
            if let steps = day.steps { LabeledContent("Steps", value: Int(steps).formatted()) }
            if let km = day.km {
              LabeledContent(
                "Walking and running",
                value: km.formatted(.number.precision(.fractionLength(1))) + " km")
            }
            if let pulse = day.pulse {
              LabeledContent("Resting heart rate", value: "\(Int(pulse.rounded())) bpm")
            }
            if let cardio = day.cardio {
              LabeledContent(
                "VO₂ max",
                value: cardio.formatted(.number.precision(.fractionLength(1))) + " mL/kg/min")
            }
          }.padding(.vertical, 10)
        }.font(TypeStyle.detail).tint(Ink.secondary).padding(.vertical, 8).healthCard()
      }
    }
  }
}

private struct HealthPair: View {
  let left, value, right, other: String
  @Environment(\.dynamicTypeSize) private var size
  private func stat(_ key: String, _ number: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(key).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      Text(number).font(.title2.weight(.medium).monospacedDigit()).minimumScaleFactor(0.75)
    }.accessibilityElement(children: .combine)
  }
  var body: some View {
    let layout =
      size.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top))
    layout {
      stat(left, value)
      if !size.isAccessibilitySize { Spacer(minLength: 4) }
      if !right.isEmpty { stat(right, other) }
    }.padding(.vertical, 12).healthCard()
  }
}

struct HealthDetails<Extra: View>: View {
  let first: HealthRoute
  let days: [HealthDay]
  let window: HealthWindow
  let useHealth: Bool
  let retry: () -> Void
  let message: String
  @ViewBuilder let extra: (HealthRoute) -> Extra
  @State private var path: [HealthRoute] = []
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack(path: $path) {
      page(first).navigationDestination(for: HealthRoute.self) { route in page(route) }
    }.presentationDragIndicator(.visible)
  }
  private func open(_ route: HealthRoute) {
    if route == first {
      path.removeAll()
    } else if let i = path.firstIndex(of: route) {
      path.removeSubrange((i + 1)..<path.count)
    } else {
      path.append(route)
    }
  }
  private func event(_ route: HealthRoute) -> HealthDay.Activity? {
    guard case .activity(let date, let id) = route, let day = days.first(where: { $0.id == date })
    else { return nil }
    return (day.moves.map(HealthDay.Activity.workout) + day.activities.filter(\.isMeditation)).first
    { $0.id == id }
  }
  private func page(_ route: HealthRoute) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if !message.isEmpty { HealthWarning(message: message, retry: retry) }
        switch route {
        case .sleep:
          SleepHistory(days: days, window: window, open: open)
        case .training, .meditation:
          SessionHistory(days: days, window: window, training: route == .training, open: open)
        case .pulse:
          HealthTrendChart(
            days: days, field: \.pulse, unit: "bpm", color: Ink.Data.pulse, span: window.span)
        case .cardio:
          HealthTrendChart(
            days: days, field: \.cardio, unit: "mL/kg/min", color: Ink.Data.running,
            span: window.span)
        case .night(let date):
          if let day = days.first(where: { $0.id == date }) {
            let sessions = day.sleepSessions
            Text(date, style: .date).font(TypeStyle.label)
            HealthPair(
              left: "Time asleep", value: healthDuration(day.slept),
              right: sessions.count > 1 ? "Sessions" : (sessions.isEmpty ? "" : "Sleep window"),
              other: sessions.count > 1 ? String(sessions.count) : (sessions.first?.timeRange ?? ""))
            if day.slept == 0 {
              Text("Included in your daily average.").font(TypeStyle.detail).foregroundStyle(
                Ink.secondary)
              Button("Add sleep", systemImage: "plus") { open(.add(date)) }.buttonStyle(.glass)
            } else if day.slept == nil {
              Text("No sleep reading available.").foregroundStyle(Ink.secondary)
            } else {
              SleepStages(sessions: sessions)
            }
            HealthJournal(day: day, useHealth: useHealth, except: route, open: open)
          }
        case .activity(let date, _):
          if let activity = event(route), let day = days.first(where: { $0.id == date }) {
            Text(
              activity.start?.formatted(date: .complete, time: .shortened)
                ?? date.formatted(date: .complete, time: .omitted)
            ).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            switch activity {
            case .workout(let move):
              WorkoutDetail(move: move)
            case .meditation(let interval):
              HealthPair(
                left: "Mindful minutes", value: healthDuration(interval.duration),
                right: "Finished", other: interval.end.formatted(date: .omitted, time: .shortened))
            }
            extra(route)
            HealthJournal(day: day, useHealth: useHealth, except: route, open: open)
          } else {
            Text("This session is no longer available.")
          }
        case .add: EmptyView()
        }
        if case .activity = route { EmptyView() } else { extra(route) }
      }.padding(Measure.gutter)
    }.background(Ink.canvas).navigationTitle(event(route)?.name ?? route.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
  }
}

struct HealthWarning: View {
  let message: String
  let retry: () -> Void
  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "exclamationmark.circle").foregroundStyle(Ink.warning)
      Text(message).font(TypeStyle.caption).frame(maxWidth: .infinity, alignment: .leading)
      Button("Retry", action: retry).font(TypeStyle.filter).frame(minHeight: 44)
    }.healthCard()
  }
}

private struct SessionHistory: View {
  let days: [HealthDay]
  let window: HealthWindow
  let training: Bool
  let open: (HealthRoute) -> Void
  @State private var filter: String?
  private func matches(_ item: HealthDay.Activity) -> Bool {
    if training == item.isMeditation { return false }
    return filter == nil || item.name == filter
  }
  var body: some View {
    let types = Set(days.flatMap(\.training).map(\.name)).sorted()
    let events = days.flatMap(\.activities).filter(matches)
    let count = days.count { $0.activities.contains(where: matches) }
    Text(window.label).font(TypeStyle.label)
    if training && types.count > 1 {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach([String?.none] + types.map(Optional.some), id: \.self) { kind in
            Button {
              filter = kind
            } label: {
              Text(kind ?? "All").padding(.horizontal, 13).padding(.vertical, 7)
                .background(filter == kind ? Ink.primary.opacity(0.20) : Ink.surface, in: Capsule())
            }.frame(minHeight: 44).accessibilityAddTraits(filter == kind ? .isSelected : [])
          }
        }
      }.font(TypeStyle.filter).buttonStyle(.plain)
    }
    if events.isEmpty {
      Text("No sessions recorded in this period.").foregroundStyle(Ink.secondary)
    } else {
      HealthPair(
        left: healthCount(count, training ? "training day" : "day"),
        value: healthCount(events.count, "session"), right: training ? "Time" : "Mindful minutes",
        other: healthDuration(events.reduce(0) { $0 + $1.seconds }))
      if training && (filter != nil || types.count == 1) {
        let km = days.flatMap(\.training).filter { filter == nil || filter == $0.name }.compactMap(
          \.km
        ).reduce(0, +)
        if km > 0 {
          Text(km.formatted(.number.precision(.fractionLength(1))) + " km total").font(
            TypeStyle.label)
        }
      }
      LazyVStack(spacing: 0) {
        ForEach(days.reversed()) { day in
          ForEach(day.activities.reversed().filter(matches)) { session in
            SessionLine(day: day.id, event: session, fullDate: true, open: open)
              .accessibilityIdentifier("History " + session.name)
            Divider()
          }
        }
      }
    }
  }
}

private struct SleepHistory: View {
  let days: [HealthDay]
  let window: HealthWindow
  let open: (HealthRoute) -> Void
  private func typicalTime(_ wake: Bool) -> String? {
    let cal = window.calendar
    let times: [Int] = days.compactMap { day in
      guard let main = day.sleepSessions.max(by: { $0.seconds < $1.seconds }) else { return nil }
      let date = wake ? main.end : main.start
      let hour = cal.component(.hour, from: date)
      return (date < day.id ? hour - 24 : hour) * 60 + cal.component(.minute, from: date)
    }
    guard !times.isEmpty else { return nil }
    let minutes = (Int((Double(times.reduce(0, +)) / Double(times.count)).rounded()) + 1440) % 1440
    return String(format: "%02d:%02d", minutes / 60, minutes % 60)
  }
  var body: some View {
    let nights = days.compactMap(\.slept)
    Text(window.label).font(TypeStyle.label)
    HealthPair(
      left: "Daily average", value: healthDuration(days.mean(\.slept)), right: "Days at 0h",
      other: nights.isEmpty ? "—" : String(nights.count { $0 == 0 }))
    if let onset = typicalTime(false), let wake = typicalTime(true) {
      LabeledContent("Average main sleep window", value: onset + " – " + wake).font(TypeStyle.detail)
    }
    if window.span == .week || window.span == .month {
      Text("Time asleep by wake date").font(TypeStyle.headline)
      HealthWeekdays()
      let offset = (window.calendar.component(.weekday, from: window.start) + 5) % 7
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 6)
      {
        ForEach(0..<offset, id: \.self) { _ in Color.clear.frame(height: 1) }
        ForEach(days) { day in
          Button {
            open(.night(day.id))
          } label: {
            VStack(spacing: 4) {
              Spacer(minLength: 0)
              if let t = day.slept, t > 0 {
                RoundedRectangle(cornerRadius: 4).fill(Ink.Data.sleep).frame(
                  width: 14, height: max(2, 60 * t / (nights.max() ?? t)))
              } else {
                Text(day.slept == 0 ? "0h" : "—").foregroundStyle(Ink.Data.sleep)
              }
              Text(day.id, format: .dateTime.day()).foregroundStyle(Ink.secondary)
            }.frame(maxWidth: .infinity).frame(height: 83).contentShape(Rectangle()).font(.caption)
          }.accessibilityLabel(
            day.id.formatted(date: .complete, time: .omitted) + ", " + healthDuration(day.slept)
          ).accessibilityIdentifier("Sleep day " + String(window.calendar.component(.day, from: day.id)))
        }
      }.dynamicTypeSize(...DynamicTypeSize.xxLarge).buttonStyle(.plain)
    }
    DisclosureGroup("All days (\(nights.count) included)") {
      LazyVStack {
        ForEach(days.reversed()) { day in
          HealthLine(
            title: day.id.formatted(date: .abbreviated, time: .omitted),
            note: day.sleepSummary ?? "", value: healthDuration(day.slept), symbol: "moon.fill",
            color: Ink.Data.sleep
          ) { open(.night(day.id)) }
        }
      }
    }.tint(Ink.secondary).font(TypeStyle.filter)
  }
}

private struct WorkoutDetail: View {
  let move: Movement
  private func clock(_ t: Double) -> String {
    let s = Int(t.rounded())
    return s >= 3600
      ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
      : String(format: "%d:%02d", s / 60, s % 60)
  }
  private func color(_ id: Int) -> Color {
    let colors: [Color] = [
      Ink.Data.steps, Ink.Data.running, .green, Ink.Data.lifting, Ink.Data.pulse,
    ]
    return colors.indices.contains(id - 1) ? colors[id - 1] : Ink.secondary
  }
  var body: some View {
    if move.activities.count > 1 {
      Text(move.activities.joined(separator: " + ")).font(TypeStyle.headline)
    }
    HealthPair(
      left: "Workout time", value: clock(move.seconds),
      right: move.averageBPM == nil ? "" : "Average heart rate",
      other: move.averageBPM.map { String(Int($0.rounded())) + " bpm" } ?? "")
    if let km = move.km {
      LabeledContent("Distance", value: km.formatted(.number.precision(.fractionLength(2))) + " km")
    }
    if !move.zones.isEmpty {
      Text("Heart rate zones").font(TypeStyle.headline)
      VStack(spacing: 0) {
        GeometryReader { g in
          HStack(spacing: 0) {
            ForEach(move.zones) { band in
              color(band.id).frame(
                width: g.size.width * band.seconds / max(1, move.seconds, move.zoneSeconds))
            }
          }
        }.frame(height: 12).background(Ink.outline).clipShape(Capsule()).accessibilityHidden(true)
          .padding(.vertical, 13)
        ForEach(move.zones) { band in
          Divider()
          LabeledContent {
            Text(clock(band.seconds)).monospacedDigit()
          } label: {
            Text("Zone \(band.id)").foregroundStyle(color(band.id))
          }.font(TypeStyle.detail).padding(.vertical, 9)
        }
      }.healthCard()
      if move.unclassified >= 0.5 {
        Text(clock(move.zoneSeconds) + " in zones · " + clock(move.unclassified) + " unclassified")
          .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      }
    }
  }
}
