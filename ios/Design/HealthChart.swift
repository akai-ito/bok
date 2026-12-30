import ParallaxLogic
import SwiftUI

extension SleepPart.Stage {
  var title: String {
    switch self {
    case .unspecified: "Asleep"
    case .deep: "Deep"
    case .core: "Core"
    case .rem: "REM"
    case .awake: "Awake"
    }
  }
}

extension Ink.Data {
  static let meditation = Color(red: 0.58, green: 0.77, blue: 0.85)
  static let lifting = Color(red: 0.91, green: 0.73, blue: 0.48)
  static let running = InkRole.sage.color
  static let steps = Color(red: 0.52, green: 0.8, blue: 0.94)
  static let pulse = InkRole.rose.color
  static func stage(_ value: SleepPart.Stage) -> Color {
    switch value {
    case .deep: Color(red: 0.38, green: 0.26, blue: 0.85)
    case .rem: Color(red: 0.32, green: 0.93, blue: 0.91)
    case .awake: Color(red: 1, green: 0.35, blue: 0.38)
    case .core: Color(red: 0.20, green: 0.57, blue: 1)
    case .unspecified: sleep
    }
  }
  static func movement(_ name: String) -> Color {
    switch name {
    case "Strength": lifting
    case "Running": Color(red: 0.55, green: 0.81, blue: 0.67)
    case "Walking": steps
    default: Color(red: 0.84, green: 0.63, blue: 0.77)
    }
  }
}

func healthDuration(_ seconds: Double?) -> String {
  guard let seconds else { return "—" }
  if seconds == 0 { return "0h" }
  return healthMinutes(Int((seconds / 60).rounded()))
}

private func healthMinutes(_ minutes: Int) -> String {
  if minutes == 0 { return "<1 min" }
  return minutes >= 60 ? "\(minutes/60)h \(minutes%60)m" : "\(minutes) min"
}

extension Movement {
  var symbol: String {
    Self.icon(name)
  }
  static func icon(_ name: String) -> String {
    switch name {
    case "Running": "figure.run"
    case "Strength": "dumbbell.fill"
    case "Cycling": "bicycle"
    case "Swimming": "figure.pool.swim"
    case "Yoga": "figure.yoga"
    case "Hiking": "figure.hiking"
    case "Walking": "figure.walk"
    case "Rowing": "figure.rower"
    case "Pilates": "figure.pilates"
    case "Core": "figure.core.training"
    case "Intervals": "figure.highintensity.intervaltraining"
    case "Stairs": "figure.stairs"
    default: "figure.mixed.cardio"
    }
  }
}

extension SleepSession {
  var timeRange: String {
    start.formatted(date: .omitted, time: .shortened) + " – "
      + end.formatted(date: .omitted, time: .shortened)
  }
}

struct SleepStages: View {
  let sessions: [SleepSession]

  private func strip(_ session: SleepSession) -> some View {
    Canvas { context, size in
      let scale = size.width / session.end.timeIntervalSince(session.start)
      for part in session.parts {
        let x = part.start.timeIntervalSince(session.start) * scale
        let width = max(1, part.end.timeIntervalSince(part.start) * scale)
        let rect = CGRect(x: x, y: 0, width: width, height: size.height)
        context.fill(Path(rect), with: .color(Ink.Data.stage(part.stage)))
      }
    }.frame(height: 24).clipShape(.rect(cornerRadius: 5)).accessibilityHidden(true)
  }

  var body: some View {
    let breakdown = SleepBreakdown(sessions)
    VStack(alignment: .leading, spacing: 14) {
      Text("Sleep stages").font(TypeStyle.headline)
      ForEach(Array(sessions.enumerated()), id: \.element.id) { i, session in
        VStack(alignment: .leading, spacing: 7) {
          if sessions.count > 1 {
            LabeledContent {
              Text(healthMinutes(breakdown.sessionMinutes[i])).foregroundStyle(Ink.primary)
            } label: {
              Text(session.timeRange).foregroundStyle(Ink.secondary)
            }.font(TypeStyle.filter).monospacedDigit()
              .accessibilityElement(children: .combine)
              .accessibilityIdentifier("Sleep session")
          }
          strip(session)
          if sessions.count == 1 {
            HStack {
              Text(session.start, style: .time)
              Spacer()
              Text(session.end, style: .time)
            }.foregroundStyle(Ink.secondary)
          }
        }
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), alignment: .leading)], spacing: 8) {
        ForEach([SleepPart.Stage.deep, .core, .rem, .awake, .unspecified], id: \.self) { stage in
          if let length = breakdown.stageSeconds[stage], length > 0 {
            VStack(alignment: .leading, spacing: 3) {
              HStack(spacing: 4) {
                Circle().fill(Ink.Data.stage(stage)).frame(width: 7, height: 7)
                Text(stage.title)
              }.foregroundStyle(Ink.secondary)
              Text(healthDuration(length))
            }.accessibilityElement(children: .combine)
          }
        }
      }
    }.font(.caption)
  }
}

extension HealthDay.Activity {
  var name: String {
    switch self {
    case .workout(let move): move.name
    case .meditation: "Meditation"
    }
  }
  var color: Color { isMeditation ? Ink.Data.meditation : Ink.Data.movement(name) }
  @ViewBuilder var icon: some View {
    switch self {
    case .workout(let move): Image(systemName: move.symbol)
    case .meditation: Image(systemName: "figure.mind.and.body")
    }
  }
}

enum HealthRoute: Hashable, Identifiable {
  case sleep, training, meditation, pulse, cardio
  case night(Date)
  case activity(Date, String)
  case add(Date)
  var id: Self { self }
  var title: String {
    switch self {
    case .sleep, .night: "Sleep"
    case .training: "Training"
    case .meditation: "Meditation"
    case .cardio: "VO₂ max"
    case .pulse: "Resting heart rate"
    case .activity: "Session"
    case .add: "Add sleep"
    }
  }
}

extension HealthWindow {
  var label: String {
    switch span {
    case .week:
      (start..<days.last!).formatted(.interval.day().month(.abbreviated).year())
    case .month: start.formatted(.dateTime.month(.wide).year())
    case .quarter:
      "Q\((calendar.component(.month,from:start)-1)/3+1) \(calendar.component(.year,from:start))"
    case .year: start.formatted(.dateTime.year())
    }
  }
}

extension HealthDay {
  var sleepDuration: String {
    guard let slept else { return "—" }
    return slept == 0 ? "0h" : healthMinutes(SleepBreakdown(sleepSessions).minutes)
  }

  var sleepSummary: String? {
    let sessions = sleepSessions
    return sessions.count > 1 ? healthCount(sessions.count, "session") : sessions.first?.timeRange
  }

  var spokenSummary: String {
    let sessions = activities.map { event in
      event.name
        + (event.start.map { " at " + $0.formatted(date: .omitted, time: .shortened) } ?? "") + ", "
        + healthDuration(event.seconds)
    }
    return
      ([
        id.formatted(date: .complete, time: .omitted),
        slept == nil ? "No sleep reading" : sleepDuration + " sleep",
        sleepSessions.count > 1 ? healthCount(sleepSessions.count, "sleep session") : nil,
      ].compactMap { $0 } + sessions).joined(separator: ", ")
  }
}

func healthCount(_ n: Int, _ unit: String) -> String {
  "\(n) \(unit)" + (n == 1 ? "" : "s")
}

extension View {
  func healthCard() -> some View {
    self.padding(.horizontal, Measure.content).padding(.vertical, 4)
      .background(Ink.surface, in: .rect(cornerRadius: Measure.cardRadius))
  }
}

struct HealthWeekdays: View {
  var body: some View {
    let names = Calendar.current.veryShortStandaloneWeekdaySymbols
    HStack(spacing: 0) {
      ForEach(1...7, id: \.self) { n in
        Text(names[n % 7]).frame(maxWidth: .infinity)
      }
    }.font(.caption.weight(.medium)).foregroundStyle(Ink.secondary).accessibilityHidden(true)
  }
}

// The date and totals occupy the edges. Lift those labels only when an icon needs
// their space, so even a late-night session stays directly above its time band.
private struct TimelineHeader: Layout {
  let blocks: [HealthDay.TimelineBlock]
  static let inset: CGFloat = 11

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(proposal.width ?? 320, subviews, nil)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    _ = arrange(bounds.width, subviews, bounds.origin)
  }

  private func arrange(_ width: CGFloat, _ views: Subviews, _ origin: CGPoint?) -> CGSize {
    let w = width.isFinite ? max(0, width) : 320
    let track = max(1, w - Self.inset * 2)
    let left = views[0].sizeThatFits(.unspecified)
    let right = views[1].sizeThatFits(.unspecified)
    let line = max(20, left.height, right.height)
    let centers = HealthDay.timelineCenters(blocks, width: track).map { $0 + Self.inset }
    let separate = centers.contains { $0 < left.width + 14 || $0 > w - right.width - 14 }
    let wrap = left.width + right.width + 6 > w
    let height = line * (wrap ? 2 : 1) + (separate ? line : 0)
    if let origin {
      let y = origin.y + line / 2
      views[0].place(at: CGPoint(x: origin.x, y: y), anchor: .leading, proposal: .unspecified)
      views[1].place(
        at: CGPoint(x: origin.x + w, y: wrap ? y + line : y), anchor: .trailing,
        proposal: .unspecified)
      for (i, icon) in views.dropFirst(2).enumerated() {
        let bottom = origin.y + height - line / 2
        icon.place(
          at: CGPoint(x: origin.x + centers[i], y: bottom),
          anchor: .center, proposal: .unspecified)
      }
    }
    return CGSize(width: w, height: height)
  }
}

struct HealthChart: View {
  let window: HealthWindow
  let days: [HealthDay]
  @Binding var selected: Date
  var showSteps = false
  var useHealth = true
  var trainingAvailable = true
  let open: (HealthRoute) -> Void
  let month: (Date) -> Void
  @Environment(\.dynamicTypeSize) private var size
  private var wide: Bool { window.span == .quarter || window.span == .year }
  private var trained: Int { days.count { !$0.training.isEmpty } }
  private var sessions: Int { days.reduce(0) { $0 + $1.training.count } }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.content) {
      summary
      switch window.span {
      case .week: week
      case .month: calendar
      case .quarter, .year: history
      }
      if !wide, let day = days.first(where: { $0.id == selected }) {
        HealthJournal(day: day, useHealth: useHealth, open: open)
      }
    }.buttonStyle(.plain)
  }

  private var summary: some View {
    VStack(spacing: 0) {
      let layout =
        size.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top))
      layout {
        if useHealth {
          metric(
            .sleep, "moon.fill", Ink.Data.sleep, healthDuration(days.mean(\.slept)),
            "Daily average")
        }
        metric(
          .training, "dumbbell", Ink.Data.lifting,
          trainingAvailable ? healthCount(sessions, "session") : "—",
          trainingAvailable
            ? healthCount(trained, "day") + " · "
              + healthDuration(days.reduce(0) { $0 + $1.seconds }) : "Unavailable")
      }.padding(.vertical, 10)
      if useHealth {
        Divider()
        Button {
          open(.meditation)
        } label: {
          let line =
            size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
          line {
            Label("Meditation", systemImage: "figure.mind.and.body").foregroundStyle(
              Ink.Data.meditation)
            if !size.isAccessibilitySize { Spacer(minLength: 1) }
            Text(
              days.mindfulDays > 0
                ? healthDuration(days.mindfulSeconds) + " · " + healthCount(days.mindfulDays, "day")
                : "—")
            if !size.isAccessibilitySize {
              Image(systemName: "chevron.right").glyph(11).foregroundStyle(.tertiary)
            }
          }.font(TypeStyle.detail).frame(
            maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading
          ).contentShape(Rectangle())
        }.accessibilityIdentifier("Meditation history")
      }
    }.healthCard()
  }
  private func metric(
    _ page: HealthRoute, _ icon: String, _ color: Color, _ value: String, _ note: String
  ) -> some View {
    let right = page == .training && useHealth && !size.isAccessibilitySize
    return Button {
      open(page)
    } label: {
      VStack(alignment: right ? .trailing : .leading, spacing: 4) {
        HStack(spacing: 5) {
          Label(page.title, systemImage: icon).foregroundStyle(color)
          Image(systemName: "chevron.right").glyph(10).foregroundStyle(.tertiary)
        }.font(TypeStyle.filter)
        Text(value).font(.title.weight(.semibold).monospacedDigit()).tracking(-0.8)
          .lineLimit(size.isAccessibilitySize ? 2 : 1).minimumScaleFactor(0.65)
        Text(note).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      }.frame(maxWidth: .infinity, alignment: right ? .trailing : .leading).contentShape(
        Rectangle())
    }.accessibilityIdentifier(page.title + " history")
  }

  private var calendar: some View {
    let offset = (window.calendar.component(.weekday, from: window.start) + 5) % 7
    return VStack(spacing: 3) {
      HealthWeekdays()
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0)
      {
        ForEach(0..<offset, id: \.self) { _ in Color.clear.frame(height: 1) }
        ForEach(Array(window.days.enumerated()), id: \.element) { i, date in
          if i < days.count {
            let day = days[i]
            Button {
              selected = date
            } label: {
              VStack(spacing: 3) {
                Text(date, format: .dateTime.day())
                  .font(.subheadline.weight(day.activities.isEmpty ? .regular : .semibold))
                  .foregroundStyle(
                    day.activities.isEmpty && date != selected ? Ink.secondary : Ink.primary
                  )
                  .overlay(alignment: .topTrailing) {
                    if !day.meditations.isEmpty {
                      Circle().fill(Ink.Data.meditation).frame(width: 5, height: 5).offset(x: 6)
                    }
                  }.overlay(alignment: .bottom) {
                    if window.calendar.isDateInToday(date) {
                      Capsule().frame(width: 10, height: 2).offset(y: 1)
                    }
                  }
                marks(day.training.flatMap(\.activities))
              }.frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
                .background(
                  selected == date ? Ink.primary.opacity(0.17) : .clear, in: .rect(cornerRadius: 12)
                )
            }.accessibilityLabel(day.spokenSummary)
              .accessibilityAddTraits(selected == date ? .isSelected : [])
              .overlay(alignment: .bottom) { Divider() }
          } else {
            VStack(spacing: 3) {
              Text(date, format: .dateTime.day()).font(.subheadline)
              Color.clear.frame(height: 20)
            }
            .frame(maxWidth: .infinity, minHeight: 52).foregroundStyle(.tertiary)
            .accessibilityHidden(true)
          }
        }
      }.dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
  }
  private func marks(_ names: [String]) -> some View {
    GeometryReader { frame in
      let side = min(21, max(12, (frame.size.width - 3) / 2))
      HStack(spacing: 2) {
        ForEach(Array(names.prefix(2).enumerated()), id: \.offset) { i, name in
          Image(systemName: Movement.icon(name)).font(.system(size: side * 0.61, weight: .semibold))
            .foregroundStyle(Ink.canvas).frame(width: side, height: side)
            .background(Ink.Data.movement(name), in: Circle())
            .overlay(alignment: .topTrailing) {
              if i == 1 && names.count > 2 {
                Text("\(names.count)").font(.system(size: 10, weight: .bold)).padding(1)
                  .background(Ink.canvas, in: Circle()).offset(x: 2, y: -5)
              }
            }
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }.frame(height: 21)
  }

  private var week: some View {
    VStack(spacing: 2) {
      HStack(spacing: 0) {
        ForEach(0..<6, id: \.self) { i in
          if i != 0 { Spacer(minLength: 1) }
          Text(["18", "00", "06", "12", "18", "24"][i]).frame(width: TimelineHeader.inset * 2)
        }
      }.font(.caption2.monospacedDigit()).foregroundStyle(Ink.secondary).padding(.horizontal, 5)
      ForEach(Array(window.days.enumerated()), id: \.element) { i, date in
        if i < days.count {
          let day = days[i]
          let blocks = day.timelineBlocks
          let untimed = day.training.filter { $0.start == nil }
          Button {
            selected = date
          } label: {
            VStack(alignment: .leading, spacing: 3) {
              TimelineHeader(blocks: blocks) {
                Text(date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                HStack(spacing: 5) {
                  if let first = untimed.first {
                    Image(systemName: first.symbol).foregroundStyle(Ink.Data.movement(first.name))
                    if untimed.count > 1 { Text(untimed.count.formatted()) }
                  }
                  if showSteps, let steps = day.steps {
                    Label(Int(steps).formatted(), systemImage: "figure.walk")
                      .foregroundStyle(Ink.Data.steps)
                  }
                  if useHealth {
                    Text(day.sleepDuration).foregroundStyle(Ink.secondary).monospacedDigit()
                  }
                }
                ForEach(blocks) { block in
                  block.activity.icon.font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(block.activity.color).accessibilityHidden(true)
                }
              }.font(.caption.weight(.medium)).dynamicTypeSize(...DynamicTypeSize.xxLarge)
              Canvas { ctx, frame in
                func band(_ start: Double, _ end: Double, _ color: Color) {
                  let x = start * frame.width / 30
                  let length = (min(30, end) - start) * frame.width / 30
                  guard length > 0 else { return }
                  let width = max(1.5, length)
                  let rect = CGRect(
                    x: x + (length - width) / 2, y: 0, width: width, height: frame.height)
                  ctx.fill(
                    Path(roundedRect: rect, cornerRadius: min(2, length / 3)), with: .color(color))
                }
                for part in day.sleep where part.stage != .awake {
                  band(day.clockHour(part.start), day.clockHour(part.end), Ink.Data.sleep)
                }
                for i in 1...4 {
                  let r = CGRect(
                    x: Double(i) * frame.width / 5, y: 0, width: 1, height: frame.height)
                  ctx.fill(Path(r), with: .color(Ink.primary.opacity(0.16)))
                }
                for block in blocks {
                  band(block.hour, block.endHour, block.activity.color)
                }
              }.padding(.horizontal, TimelineHeader.inset).frame(height: 12)
                .background(Ink.quietControl).clipShape(.rect(cornerRadius: 4))
            }.padding(.horizontal, 5).frame(minHeight: 46).contentShape(Rectangle())
              .background(
                selected == date ? Ink.primary.opacity(0.17) : .clear, in: .rect(cornerRadius: 10))
          }.accessibilityLabel(day.spokenSummary).accessibilityAddTraits(
            selected == date ? .isSelected : [])
        } else {
          VStack(alignment: .leading, spacing: 4) {
            Text(date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated)).font(
              .caption)
            RoundedRectangle(cornerRadius: 4).fill(Ink.quietControl).frame(height: 12)
          }.foregroundStyle(.tertiary).padding(.horizontal, 5).frame(minHeight: 46)
            .accessibilityHidden(true)
        }
      }
    }
  }

  private var history: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(HealthPeriod.groups(days, monthly: true, calendar: window.calendar).reversed()) {
        group in
        Button {
          month(group.id)
        } label: {
          let layout =
            size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 12))
          layout {
            Text(group.id, format: .dateTime.month(.abbreviated)).frame(
              minWidth: 42, alignment: .leading)
            if useHealth {
              VStack(alignment: .leading, spacing: 5) {
                Label(healthDuration(group.sleep), systemImage: "moon.fill").foregroundStyle(
                  Ink.Data.sleep)
                GeometryReader { g in
                  if let sleep = group.sleep {
                    Capsule().fill(Ink.Data.sleep).frame(
                      width: g.size.width * min(1, sleep / (12 * 3600)))
                  }
                }.frame(height: 5).background(Ink.quietControl, in: Capsule())
              }.frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: size.isAccessibilitySize ? .leading : .trailing, spacing: 3) {
              Text(trainingAvailable ? healthCount(group.trained, "day") : "—").foregroundStyle(
                Ink.Data.lifting)
              Text(
                trainingAvailable ? healthDuration(group.days.reduce(0) { $0 + $1.seconds }) : "—"
              ).foregroundStyle(Ink.secondary).font(TypeStyle.caption)
            }
            if !size.isAccessibilitySize {
              Image(systemName: "chevron.right").glyph(11).foregroundStyle(.tertiary)
            }
          }.font(TypeStyle.detail).padding(.vertical, 10).contentShape(Rectangle())
        }.accessibilityIdentifier("Open month")
        Divider()
      }
    }
  }
}
