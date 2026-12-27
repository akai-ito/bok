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
  let minutes = Int((seconds / 60).rounded())
  if minutes == 0 && seconds > 0 { return "<1 min" }
  return minutes >= 60 ? "\(minutes/60)h \(minutes%60)m" : "\(minutes) min"
}

struct HealthChart: View {
  let days: [HealthDay]
  @Binding var selection: Date?
  var showSteps = false
  var onSleep: () -> Void
  var onTraining: () -> Void
  var onMeditation: (() -> Void)?
  var openPeriod: (ClosedRange<Date>) -> Void
  private var chosen: HealthDay? { days.first { $0.id == selection } }
  private var shown: [HealthDay] { chosen.map { [$0] } ?? days }
  @Environment(\.dynamicTypeSize) private var dynamicSize
  @State private var timelineWidth: CGFloat = 320
  private var yearly: Bool { days.count > 90 }
  private var hasTraining: Bool { days.contains { !$0.moves.isEmpty } }
  private var trained: Int { days.filter { !$0.training.isEmpty }.count }
  var body: some View {
    VStack(spacing: 12) {
      VStack(spacing: 0) {
        let measureLayout =
          dynamicSize.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top))
        measureLayout {
          Button(action: onSleep) {
            VStack(alignment: .leading, spacing: 3) {
              HStack(spacing: 5) {
                Label("Sleep", systemImage: "moon.fill").foregroundStyle(Ink.Data.sleep)
                Image(systemName: "chevron.right").glyph(10).foregroundStyle(.tertiary)
              }
              Text(healthDuration(shown.mean(\.slept))).font(
                .largeTitle.weight(.medium).monospacedDigit()
              ).tracking(-1.1)
              Text(sleepNote).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
          }
          Button(action: onTraining) {
            VStack(alignment: dynamicSize.isAccessibilitySize ? .leading : .trailing, spacing: 3) {
              HStack(spacing: 5) {
                Label("Training", systemImage: "dumbbell").foregroundStyle(Ink.Data.lifting)
                Image(systemName: "chevron.right").glyph(10).foregroundStyle(.tertiary)
              }
              Text(trainingValue).font(.largeTitle.weight(.medium).monospacedDigit()).tracking(-1.1)
              Text(trainingNote).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            }.frame(
              maxWidth: .infinity, alignment: dynamicSize.isAccessibilitySize ? .leading : .trailing
            )
          }.accessibilityHint("Opens training history")
        }.buttonStyle(.plain).font(TypeStyle.filter).lineLimit(2).minimumScaleFactor(0.65).padding(
          .bottom, 12)
        if let onMeditation {
          Divider()
          Button(action: onMeditation) {
            MeditationSummary(days: shown)
          }.buttonStyle(.plain).accessibilityIdentifier("Meditation history")
        }
      }
      .padding(.horizontal, Measure.content).padding(.top, 14)
      .padding(.bottom, onMeditation == nil ? 2 : 0)
      .background(Ink.surface, in: .rect(cornerRadius: Measure.cardRadius))
      if days.count > 31 {
        if chosen == nil { change }
        comparison
      } else if !days.isEmpty {
        if days.count <= 7 { weekView } else { monthView }
        if days.count > 7, let chosen, !chosen.sleep.isEmpty { SleepStages(day: chosen) }
      }
      let missing = days.filter { $0.slept == 0 }.count
      if missing > 0 {
        HStack(spacing: Measure.tight) {
          if days.count > 7 && days.count <= 31 {
            Circle().stroke(lineWidth: 1).frame(width: 6, height: 6)
          }
          Text("\(missing) missing \(missing == 1 ? "night" : "nights") counted as 0h")
        }.font(.caption).foregroundStyle(Ink.secondary)
      }
    }.sensoryFeedback(.selection, trigger: selection)
  }
  private var sleepNote: String {
    if let d = chosen {
      let asleep = d.sleep.filter { $0.stage != .awake }
      guard let first = asleep.first, let last = asleep.last else {
        return d.countMissing ? "Missing · counted as 0" : "No record"
      }
      return first.start.formatted(date: .omitted, time: .shortened) + " – "
        + last.end.formatted(date: .omitted, time: .shortened)
    }
    return days.mean(\.slept) == nil ? "No sleep records" : "Nightly average"
  }
  private var trainingValue: String {
    if let chosen { return chosen.training.isEmpty ? "—" : healthDuration(chosen.seconds) }
    return hasTraining ? "\(trained) \(trained == 1 ? "day" : "days")" : "—"
  }
  private var trainingNote: String {
    if let d = chosen {
      return d.training.isEmpty
        ? "No training logged" : d.training.map(\.name).joined(separator: " · ")
    }
    return hasTraining
      ? healthDuration(days.reduce(0) { $0 + $1.seconds }) + " total" : "No workouts recorded"
  }
  private func summary(_ d: HealthDay) -> String {
    let steps = d.steps.map { Int($0).formatted() } ?? "No"
    return
      "\(d.id.formatted(date:.abbreviated,time:.omitted)), \(healthDuration(d.slept)) sleep, \(healthDuration(d.seconds)) training"
      + d.activities.map { move in
        ", " + move.name
          + (move.start.map { " at " + $0.formatted(date: .omitted, time: .shortened) } ?? "")
          + ", " + healthDuration(move.seconds)
      }.joined()
      + (showSteps ? ", \(steps) steps" : "")
  }
  @ViewBuilder private var change: some View {
    let n = yearly ? 30 : 7
    if let delta = HealthPeriod.change(days, length: n) {
      let amount = healthDuration(Double(abs(delta)) * 60)
      let difference = delta == 0 ? "No change" : (delta < 0 ? "−" : "+") + amount + "/night"
      let format = Date.IntervalFormatStyle().day().month(.abbreviated)
      let recent = format.format(days[days.count - n].id..<days[days.count - 1].id)
      let prior = format.format(days[days.count - 2 * n].id..<days[days.count - n - 1].id)
      let layout =
        dynamicSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading))
        : AnyLayout(HStackLayout(spacing: 8))
      layout {
        HStack(spacing: 5) {
          Image(systemName: "moon.fill").foregroundStyle(Ink.Data.sleep)
          Text(difference).fontWeight(.medium)
        }.fixedSize(horizontal: true, vertical: false)
        Text("\(recent) vs \(prior)").foregroundStyle(Ink.secondary).fixedSize(
          horizontal: false, vertical: true)
      }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
          "Average sleep, \(difference), \(recent) versus \(prior)")
    }
  }

  private var comparison: some View {
    let periods = HealthPeriod.groups(days, monthly: yearly).reversed()
    let mean = days.mean(\.slept)
    let hasTraining = self.hasTraining
    let scale = max(36000, periods.compactMap(\.sleep).max() ?? 0)
    let large = dynamicSize.isAccessibilitySize
    return VStack(spacing: 0) {
      if !large {
        HStack(spacing: 6) {
          Text(yearly ? "Month" : "Week of").frame(width: 63, alignment: .leading)
          Text("Avg sleep").frame(maxWidth: .infinity, alignment: .leading)
          Text("Trained").frame(width: 67)
          if showSteps { Text("Steps/day").frame(width: 60, alignment: .trailing) }
          Color.clear.frame(width: 12, height: 1)
        }.foregroundStyle(Ink.secondary).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
      }
      ForEach(periods) { period in
        let label =
          yearly
          ? period.id.formatted(.dateTime.month(.abbreviated)) + " ’"
            + period.id.formatted(.dateTime.year(.twoDigits))
          : period.id.formatted(.dateTime.month(.abbreviated).day())
        let sleep = period.sleep
        let count = period.days.count
        let steps = compactSteps(period.days.mean(\.steps))
        let layout =
          large ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 6))
        Button {
          openPeriod(period.dates)
        } label: {
          layout {
            VStack(alignment: .leading, spacing: 2) {
              Text(label)
              if yearly
                && count
                  < (Calendar.current.range(of: .day, in: .month, for: period.id)?.count ?? count)
              {
                Text("Partial").font(.caption2).foregroundStyle(Ink.secondary)
              }
            }.frame(width: large ? nil : 63, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
              Text(healthDuration(sleep) + (large ? " average sleep" : ""))
              if let sleep, let mean {
                Canvas { context, size in
                  func x(_ seconds: Double) -> CGFloat {
                    3 + (size.width - 6) * min(1, seconds / scale)
                  }
                  let track = CGRect(x: 0, y: 3, width: size.width, height: 2)
                  context.fill(Path(track), with: .color(Ink.outline))
                  let bar = CGRect(
                    x: min(x(mean), x(sleep)), y: 2, width: abs(x(mean) - x(sleep)), height: 4)
                  context.fill(Path(bar), with: .color(Ink.Data.sleep))
                  context.fill(
                    Path(CGRect(x: x(mean), y: 0, width: 1, height: 8)), with: .color(Ink.primary))
                  context.fill(
                    Path(ellipseIn: CGRect(x: x(sleep) - 3, y: 1, width: 6, height: 6)),
                    with: .color(Ink.Data.sleep))
                }.frame(height: 8)
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 4) {
              if yearly {
                Text(
                  hasTraining ? "\(period.trained) \(period.trained == 1 ? "day" : "days")" : "—"
                )
                .foregroundStyle(period.trained > 0 ? Ink.Data.lifting : Ink.secondary)
                if period.trained > 0 {
                  Text(healthDuration(period.days.reduce(0) { $0 + $1.seconds })).font(.caption)
                    .foregroundStyle(Ink.secondary)
                }
              } else {
                Text(
                  hasTraining ? "\(period.trained)/\(count)" + (large ? " days trained" : "") : "—")
              }
              if hasTraining && !yearly {
                Canvas { context, size in
                  let width = size.width / CGFloat(count)
                  for (i, day) in period.days.enumerated() {
                    let mark = CGRect(
                      x: width * CGFloat(i), y: 1, width: max(1, width - 1), height: 6)
                    context.fill(
                      Path(roundedRect: mark, cornerRadius: 1),
                      with: .color(day.training.isEmpty ? Ink.outline : Ink.Data.lifting))
                  }
                }.frame(height: 8)
              }
            }.frame(width: large ? nil : 67, alignment: large ? .leading : .center)
            if showSteps {
              Text(steps + (large ? " steps/day" : "")).foregroundStyle(Ink.Data.steps)
                .frame(width: large ? nil : 60, alignment: .trailing)
            }
            if !large {
              Image(systemName: "chevron.right").glyph(11).foregroundStyle(Ink.secondary).frame(
                width: 12)
            }
          }.font(TypeStyle.detail.monospacedDigit()).minimumScaleFactor(0.7)
            .padding(.vertical, 8).frame(minHeight: Measure.hit).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("Open period")
          .accessibilityLabel(
            "\(label), \(healthDuration(sleep)) average sleep"
              + (hasTraining
                ? ", trained \(period.trained) days, "
                  + healthDuration(period.days.reduce(0) { $0 + $1.seconds }) : "")
              + (showSteps ? ", \(steps) steps per day" : ""))
        Divider()
      }
      if mean != nil || (hasTraining && !yearly) {
        let layout =
          large
          ? AnyLayout(VStackLayout(alignment: .leading))
          : AnyLayout(HStackLayout(spacing: Measure.content))
        layout {
          if mean != nil {
            HStack(spacing: 6) {
              Rectangle().fill(Ink.primary).frame(width: 1, height: 10)
              Text("Nightly average")
            }
          }
          if hasTraining && !yearly {
            HStack(spacing: 6) {
              RoundedRectangle(cornerRadius: 1).fill(Ink.Data.lifting).frame(width: 8, height: 6)
              Text("Training day")
            }
          }
        }.font(.caption).foregroundStyle(Ink.secondary).padding(.top, Measure.inset)
      }
    }
  }
  private func compactSteps(_ value: Double?) -> String {
    value.map { Int($0.rounded()).formatted(.number.notation(.compactName)) } ?? "—"
  }

  private func toggle(_ day: HealthDay) {
    selection = selection == day.id ? nil : day.id
  }

  private func activityRow(_ move: HealthDay.Activity) -> some View {
    let color = move.color
    let layout =
      dynamicSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 8))
    return layout {
      Label {
        Text(move.name)
      } icon: {
        move.icon
      }.fontWeight(.medium).foregroundStyle(color)
      if let start = move.start {
        Text(start, style: .time).foregroundStyle(Ink.secondary)
      }
      if !dynamicSize.isAccessibilitySize { Spacer(minLength: 0) }
      if case .workout(let workout) = move, let km = workout.km, km > 0 {
        Text(km.formatted(.number.precision(.fractionLength(1))) + " km")
      }
      Text(healthDuration(move.seconds)).monospacedDigit()
    }.font(TypeStyle.detail).padding(.horizontal, 12).padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(color.opacity(0.11), in: .rect(cornerRadius: 12))
  }

  private var weekView: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        ForEach(0...5, id: \.self) { i in
          if i > 0 { Spacer(minLength: 0) }
          Text(["18", "00", "06", "12", "18", "24"][i]).frame(width: 22)
        }
      }.font(.caption2.monospacedDigit()).foregroundStyle(Ink.secondary)
        .accessibilityLabel("Previous evening at 18:00 through midnight at the end of the day")
      ForEach(days) { day in
        Button {
          toggle(day)
        } label: {
          DayTimeline(
            day: day, steps: showSteps ? compactSteps(day.steps) : nil,
            selected: selection == day.id, width: timelineWidth
          )
          .contentShape(Rectangle())
        }.buttonStyle(.plain)
          .background(selection == day.id ? Ink.quietControl : .clear, in: .rect(cornerRadius: 10))
          .accessibilityLabel(summary(day))
          .accessibilityAddTraits(selection == day.id ? .isSelected : [])
        if selection == day.id {
          ForEach(day.activities) { move in activityRow(move).padding(.bottom, 6) }
          if !day.sleep.isEmpty { SleepStages(day: day).padding(.vertical, 12) }
        }
      }
    }.onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      timelineWidth = $0
    }
  }

  private var trainingCalendar: some View {
    let weeks = stride(from: 0, to: days.count, by: 7).map {
      Array(days[$0..<min($0 + 7, days.count)])
    }
    let large = dynamicSize.isAccessibilitySize
    return VStack(spacing: 0) {
      HStack(spacing: 0) {
        Text("Week of").frame(width: 58, alignment: .leading)
        ForEach(days.prefix(7)) { day in
          Text(day.id.formatted(.dateTime.weekday(.narrow))).frame(maxWidth: .infinity)
        }
      }.font(.caption).foregroundStyle(Ink.secondary)
      ForEach(weeks.indices, id: \.self) { index in
        let week = weeks[index]
        HStack(spacing: 0) {
          Text(week[0].id.formatted(.dateTime.day().month(.abbreviated)))
            .font(.caption).frame(width: 58, alignment: .leading)
          ForEach(week) { day in
            let moves = day.training
            Button {
              toggle(day)
            } label: {
              Group {
                if let move = moves.first(where: { $0.name == "Running" }) ?? moves.first {
                  let multiple = moves.count > 1
                  Image(systemName: move.symbol).font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Ink.canvas)
                    .frame(width: 32, height: 32)
                    .background(Ink.Data.movement(move.name), in: Circle())
                    .overlay(alignment: .topTrailing) {
                      if multiple {
                        Image(systemName: "plus.circle.fill").font(.system(size: 12))
                          .foregroundStyle(
                            Ink.primary, Ink.canvas)
                      }
                    }
                } else {
                  Text(day.id.formatted(.dateTime.day())).font(.caption).foregroundStyle(
                    Ink.secondary)
                }
              }.frame(maxWidth: .infinity, minHeight: Measure.hit)
                .background(selection == day.id ? Ink.raised : .clear, in: .rect(cornerRadius: 10))
                .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(summary(day))
              .accessibilityAddTraits(selection == day.id ? .isSelected : [])
          }
          ForEach(week.count..<7, id: \.self) { _ in
            Color.clear.frame(maxWidth: .infinity, maxHeight: Measure.hit)
          }
        }
      }
      if let chosen {
        ForEach(chosen.training) { move in activityRow(.workout(move)).padding(.top, 4) }
      }
    }.lineLimit(large ? 2 : 1).minimumScaleFactor(0.6)
  }

  private var monthView: some View {
    let full = days.count == 28
    let large = dynamicSize.isAccessibilitySize
    let gutter: CGFloat = large ? 42 : 28
    return VStack(spacing: Measure.gap) {
      if hasTraining {
        Text("Training days").font(TypeStyle.headline).frame(
          maxWidth: .infinity, alignment: .leading)
        trainingCalendar
        Divider().padding(.vertical, Measure.gap)
      }
      Text("Sleep timing").font(TypeStyle.headline).frame(maxWidth: .infinity, alignment: .leading)
      if full && chosen == nil { change }
      VStack(spacing: Measure.gap) {
        if full {
          HStack(spacing: 0) {
            Color.clear.frame(width: gutter, height: 1)
            ForEach(HealthPeriod.groups(days, monthly: false)) { week in
              VStack(spacing: Measure.tight) {
                Text(week.id.formatted(.dateTime.day().month())).foregroundStyle(Ink.secondary)
                Text(healthDuration(week.sleep)).foregroundStyle(Ink.Data.sleep)
                if showSteps {
                  HStack(spacing: 2) {
                    Image(systemName: "figure.walk")
                    Text(compactSteps(week.days.mean(\.steps)))
                  }.foregroundStyle(Ink.Data.steps)
                }
              }.padding(.horizontal, large ? 5 : 1).frame(maxWidth: .infinity)
            }
          }
        } else {
          HStack {
            Text(days[0].id.formatted(.dateTime.day().month()))
            Spacer()
            Text(days[days.count / 2].id.formatted(.dateTime.day().month()))
            Spacer()
            Text(days[days.count - 1].id.formatted(.dateTime.day().month()))
          }.foregroundStyle(Ink.secondary).padding(.leading, gutter)
        }
        HStack(spacing: 0) {
          VStack(spacing: 0) {
            ForEach(0..<5, id: \.self) { i in
              if i > 0 { Spacer() }
              Text(["18", "00", "06", "12", "18"][i])
            }
          }.foregroundStyle(Ink.secondary).frame(width: gutter, alignment: .leading)
          Canvas { context, size in
            let w = size.width / CGFloat(days.count)
            let h = size.height - 16
            for i in 0...4 {
              let y = 8 + h * CGFloat(i) / 4
              context.fill(
                Path(CGRect(x: 0, y: y, width: size.width, height: Measure.rule)),
                with: .color(Ink.primary.opacity(i == 1 ? 0.28 : 0.12)))
            }
            for (i, day) in days.enumerated() {
              let x = w * CGFloat(i)
              if i % 7 == 0 && full && i > 0 {
                context.fill(
                  Path(CGRect(x: x, y: 0, width: Measure.rule, height: size.height)),
                  with: .color(Ink.primary.opacity(0.18)))
              }
              if day.id == selection {
                context.fill(
                  Path(
                    roundedRect: CGRect(x: x, y: 0, width: w, height: size.height), cornerRadius: 4),
                  with: .color(Ink.primary.opacity(0.2)))
              }
              let width = min(19, w * 0.72)
              let centre = x + w / 2
              for span in day.sleepBlocks {
                let start = day.clockHour(span.start)
                let end = day.clockHour(span.end)
                let rect = CGRect(
                  x: centre - width / 2, y: 8 + h * start / 24, width: width,
                  height: max(1, h * (end - start) / 24))
                context.fill(
                  Path(roundedRect: rect, cornerRadius: min(2, rect.height / 3)),
                  with: .color(Ink.Data.sleep))
              }
              if day.slept == 0 {
                let dot = CGRect(x: centre - 2.5, y: size.height / 2 - 2.5, width: 5, height: 5)
                context.stroke(Path(ellipseIn: dot), with: .color(Ink.secondary), lineWidth: 1)
              }
            }
          }
        }.frame(height: large ? 230 : 172)
      }.font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.55)
        .overlay {
          GeometryReader { proxy in
            let hit: (CGFloat, Bool) -> Void = { x, tap in
              let fraction = (x - gutter) / max(1, proxy.size.width - gutter)
              let index = min(days.count - 1, max(0, Int(fraction * CGFloat(days.count))))
              let date = days[index].id
              selection = tap && selection == date ? nil : date
            }
            Color.clear.contentShape(Rectangle())
              .simultaneousGesture(
                DragGesture(minimumDistance: 10).onChanged { value in
                  if abs(value.translation.width) > abs(value.translation.height) {
                    hit(value.location.x, false)
                  }
                }.exclusively(before: SpatialTapGesture().onEnded { hit($0.location.x, true) }))
          }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showSteps ? "Sleep, training and steps" : "Sleep and training")
        .accessibilityAction(named: "Clear selection") { selection = nil }
        .accessibilityValue(chosen.map { summary($0) } ?? "Select a day")
        .accessibilityAdjustableAction { direction in
          let i =
            days.firstIndex { $0.id == selection } ?? (direction == .increment ? -1 : days.count)
          selection = days[min(days.count - 1, max(0, i + (direction == .increment ? 1 : -1)))].id
        }
    }

  }
}

extension Movement {
  fileprivate var symbol: String {
    switch name {
    case "Running": "figure.run"
    case "Strength": "dumbbell.fill"
    case "Cycling": "bicycle"
    case "Swimming": "figure.pool.swim"
    case "Yoga": "figure.yoga"
    case "Hiking": "figure.hiking"
    default: "figure.mixed.cardio"
    }
  }
}

private struct SleepStages: View {
  let day: HealthDay
  var body: some View {
    if let start = day.sleep.first?.start, let end = day.sleep.last?.end, end > start {
      VStack(alignment: .leading, spacing: 8) {
        Text("Sleep stages").font(TypeStyle.headline)
        Canvas { context, size in
          let scale = size.width / end.timeIntervalSince(start)
          for part in day.sleep {
            let x = part.start.timeIntervalSince(start) * scale
            let width = max(1, part.end.timeIntervalSince(part.start) * scale)
            let rect = CGRect(x: x, y: 0, width: width, height: size.height)
            context.fill(Path(rect), with: .color(Ink.Data.stage(part.stage)))
          }
        }.frame(height: 24).clipShape(.rect(cornerRadius: 5))
        HStack {
          Text(start, style: .time)
          Spacer()
          Text(end, style: .time)
        }.foregroundStyle(Ink.secondary)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), alignment: .leading)], spacing: 8) {
          ForEach([SleepPart.Stage.deep, .core, .rem, .awake, .unspecified], id: \.self) { stage in
            let length = day.sleep.filter { $0.stage == stage }.reduce(0) {
              $0 + $1.end.timeIntervalSince($1.start)
            }
            if length > 0 {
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
}

extension HealthDay.Activity {
  fileprivate var name: String {
    switch self {
    case .workout(let move): move.name
    case .meditation: "Meditation"
    }
  }
  fileprivate var color: Color { isMeditation ? Ink.Data.meditation : Ink.Data.movement(name) }
  @ViewBuilder fileprivate var icon: some View {
    switch self {
    case .workout(let move): Image(systemName: move.symbol)
    case .meditation: MeditationIcon()
    }
  }
}

// A seated figure distinguishes a mindful session from a yoga workout.
private struct MeditationIcon: View {
  @ScaledMetric(relativeTo: .subheadline) private var side: CGFloat = 18
  var body: some View {
    Canvas { context, size in
      context.scaleBy(x: size.width / 20, y: size.height / 20)
      context.fill(
        Path(ellipseIn: CGRect(x: 7.6, y: 0, width: 4.8, height: 4.8)), with: .foreground)
      var pose = Path()
      pose.move(to: CGPoint(x: 1, y: 12))
      pose.addCurve(
        to: CGPoint(x: 10, y: 7), control1: CGPoint(x: 7, y: 12), control2: CGPoint(x: 4, y: 7))
      pose.addCurve(
        to: CGPoint(x: 19, y: 12), control1: CGPoint(x: 16, y: 7), control2: CGPoint(x: 13, y: 12))
      pose.move(to: CGPoint(x: 10, y: 7))
      pose.addLine(to: CGPoint(x: 10, y: 13))
      pose.move(to: CGPoint(x: 8, y: 18))
      pose.addCurve(
        to: CGPoint(x: 10, y: 15), control1: CGPoint(x: -1, y: 18), control2: CGPoint(x: 1, y: 12))
      pose.addCurve(
        to: CGPoint(x: 12, y: 18), control1: CGPoint(x: 19, y: 12), control2: CGPoint(x: 21, y: 18))
      context.stroke(pose, with: .foreground, style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }.frame(width: side, height: side)
  }
}

private struct MeditationSummary: View {
  let days: [HealthDay]
  @Environment(\.dynamicTypeSize) private var size
  var body: some View {
    let count = days.mindfulDays
    let time = healthDuration(days.mindfulSeconds)
    let label = "\(count) \(count == 1 ? "day" : "days")"
    let layout =
      size.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
    layout {
      Label {
        Text("Meditation")
      } icon: {
        MeditationIcon()
      }.foregroundStyle(Ink.Data.meditation)
      if !size.isAccessibilitySize { Spacer(minLength: 2) }
      if days.count == 7 {
        HStack(spacing: 4) {
          ForEach(days) { day in
            Circle().fill(day.meditations.isEmpty ? Ink.outline : Ink.Data.meditation)
              .frame(width: 9, height: 9)
          }
        }.accessibilityHidden(true)
      } else {
        Text(count == 0 ? "—" : days.count == 1 ? time : label)
          .foregroundStyle(count == 0 ? Ink.secondary : Ink.primary)
      }
      if !size.isAccessibilitySize {
        Image(systemName: "chevron.right").glyph(11).foregroundStyle(.tertiary)
      }
    }.font(TypeStyle.detail).frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
      .contentShape(Rectangle()).accessibilityElement(children: .ignore)
      .accessibilityLabel("Meditation")
      .accessibilityValue(count > 0 ? "\(label), \(time)" : "No sessions recorded")
  }
}

struct MeditationHistory: View {
  let days: [HealthDay]
  @Environment(\.dynamicTypeSize) private var size
  var body: some View {
    let large = size.isAccessibilitySize
    let count = days.mindfulDays
    VStack(alignment: .leading, spacing: Measure.content) {
      if let start = days.first?.id, let last = days.last?.id {
        if start == last {
          Text(start, style: .date)
        } else {
          Text(start..<last, format: .interval.day().month(.abbreviated).year())
        }
      }
      if count > 0 {
        Text("\(healthDuration(days.mindfulSeconds)) · \(count) \(count == 1 ? "day" : "days")")
          .font(TypeStyle.title).foregroundStyle(Ink.Data.meditation)
      } else {
        Text("No Mindful Minutes recorded for this period.").font(TypeStyle.headline)
      }
      if count == 0 {
        Text(
          "Allow your meditation app to write Mindful Minutes to Apple Health and Bok to read them."
        )
        .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      } else {
        Text("Mindful Minutes from Apple Health").font(TypeStyle.detail).foregroundStyle(
          Ink.secondary)
      }
      if days.count == 7 {
        let layout =
          large
          ? AnyLayout(VStackLayout(alignment: .leading))
          : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
        let cell = large ? AnyLayout(HStackLayout()) : AnyLayout(VStackLayout(spacing: Measure.gap))
        layout {
          ForEach(days) { day in
            cell {
              Text(day.id.formatted(.dateTime.weekday(.abbreviated))).foregroundStyle(Ink.secondary)
              Image(systemName: day.meditations.isEmpty ? "circle" : "checkmark.circle.fill")
                .font(.title2).foregroundStyle(
                  day.meditations.isEmpty ? Ink.outline : Ink.Data.meditation)
              Text(day.meditations.isEmpty ? "—" : healthDuration(day.mindfulSeconds))
            }.frame(maxWidth: .infinity, alignment: large ? .leading : .center)
              .accessibilityElement(children: .combine)
          }
        }.font(.caption).padding(.vertical, Measure.gap)
      }
      LazyVStack(alignment: .leading, spacing: Measure.inset) {
        ForEach(days.reversed().filter { !$0.meditations.isEmpty }) { day in
          Divider()
          Text(day.id.formatted(.dateTime.weekday().day().month())).font(TypeStyle.headline)
          ForEach(day.meditations, id: \.start) { session in
            LabeledContent {
              Text(healthDuration(session.duration)).monospacedDigit()
            } label: {
              Text(session.start..<session.end, format: .interval.hour().minute())
            }
          }
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct DayTimeline: View {
  let day: HealthDay
  let steps: String?
  let selected: Bool
  let width: CGFloat
  @Environment(\.dynamicTypeSize) private var size
  private let inset: CGFloat = 11
  private var date: some View {
    Text(day.id.formatted(.dateTime.weekday(.abbreviated).day())).fontWeight(.medium)
  }

  private var titles: some View {
    HStack(spacing: 8) {
      date
      if selected {
        Text(healthDuration(day.slept)).foregroundStyle(Ink.Data.sleep)
      }
      if let steps {
        HStack(spacing: 2) {
          Image(systemName: "figure.walk")
          Text(steps).fixedSize(horizontal: true, vertical: false)
        }.foregroundStyle(Ink.Data.steps)
      }
      if let untimed = day.training.first(where: { $0.start == nil }) {
        Image(systemName: untimed.symbol).foregroundStyle(Ink.Data.movement(untimed.name))
      }
    }.font(TypeStyle.caption.monospacedDigit())
  }

  private var track: CGFloat { max(1, width - 2 * inset) }

  private func icons(_ marks: [HealthDay.TimelineBlock]) -> some View {
    ForEach(marks) { mark in
      mark.activity.icon
        .dynamicTypeSize(...DynamicTypeSize.large)
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(mark.activity.color)
        .overlay(alignment: .topTrailing) {
          if mark.count > 1 {
            Image(systemName: "plus.circle.fill").font(.system(size: 10))
              .foregroundStyle(Ink.primary, Ink.canvas).offset(x: 6, y: -2)
          }
        }
        .position(x: inset + track * mark.midpoint / 30, y: 10)
    }
  }

  var body: some View {
    let timed = day.timelineBlocks
    let marks = HealthDay.timelineMarks(timed, minimumHours: 26 * 30 / track)
    let early = timed.contains { $0.midpoint < 12 }
    let separate =
      !timed.isEmpty
      && (size.isAccessibilitySize || selected
        || (early && (steps != nil || day.training.contains { $0.start == nil }))
        || timed.contains { track * $0.midpoint / 30 < 56 })
    VStack(alignment: .leading, spacing: 2) {
      if separate { titles }
      ZStack(alignment: .leading) {
        if !separate { titles }
        icons(marks.workouts)
        if !marks.stacked { icons(marks.meditations) }
      }.frame(maxWidth: .infinity, alignment: .leading).frame(
        height: size.isAccessibilitySize && !separate ? 38 : 20)
      if marks.stacked {
        ZStack { icons(marks.meditations) }.frame(height: 20)
      }
      Canvas { ctx, frame in
        let width = max(1, frame.width - 2 * inset)
        func band(_ start: Double, _ end: Double, _ color: Color) {
          let x = inset + width * start / 30
          let length = width * (min(30, end) - start) / 30
          guard length > 0 else { return }
          let rect = CGRect(x: x, y: 0, width: length, height: frame.height)
          ctx.fill(Path(roundedRect: rect, cornerRadius: min(3, length / 3)), with: .color(color))
        }
        for i in 1...4 {
          let x = inset + CGFloat(i) * width / 5
          let mark = CGRect(x: x, y: 0, width: Measure.rule, height: frame.height)
          ctx.fill(Path(mark), with: .color(Ink.primary.opacity(i == 1 ? 0.32 : 0.16)))
        }
        for span in day.sleepBlocks {
          band(day.clockHour(span.start), day.clockHour(span.end), Ink.Data.sleep.opacity(0.9))
        }
        for block in timed {
          band(block.hour, block.endHour, block.activity.color)
        }
      }.frame(height: 16).background(Ink.quietControl).clipShape(.rect(cornerRadius: 5))
    }.padding(.vertical, 7)
  }
}
