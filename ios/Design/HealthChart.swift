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
  static let lifting = Color(red: 1, green: 0.78, blue: 0.30)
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
    case "Running": running
    case "Walking": steps
    default: Color(red: 0.98, green: 0.57, blue: 0.92)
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
  var showSteps = true
  var onSleep: () -> Void
  var onTraining: () -> Void
  var openPeriod: (ClosedRange<Date>) -> Void
  private var chosen: HealthDay? { days.first { $0.id == selection } }
  private var shown: [HealthDay] { chosen.map { [$0] } ?? days }
  @Environment(\.dynamicTypeSize) private var dynamicSize
  private var yearly: Bool { days.count > 90 }
  private var hasTraining: Bool { days.contains { !$0.moves.isEmpty } }
  private var trained: Int { days.filter { !$0.training.isEmpty }.count }
  private var legend: [String] {
    var names = ["Strength", "Running"].filter { name in
      days.contains { d in d.moves.contains { $0.name == name } }
    }
    if days.contains(where: {
      $0.training.contains { $0.name != "Running" && $0.name != "Strength" }
    }) {
      names.append("Other")
    }
    return names
  }
  var body: some View {
    VStack(spacing: 12) {
      let measureLayout =
        dynamicSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top))
      measureLayout {
        Button(action: onSleep) {
          VStack(alignment: .leading, spacing: 3) {
            Label("Sleep", systemImage: "moon.fill").foregroundStyle(Ink.Data.sleep)
            Text(healthDuration(shown.mean(\.slept))).font(
              .largeTitle.weight(.medium).monospacedDigit()
            ).tracking(-1.1)
            Text(sleepNote).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
        Button(action: onTraining) {
          VStack(alignment: dynamicSize.isAccessibilitySize ? .leading : .trailing, spacing: 3) {
            Label("Training", systemImage: "dumbbell").foregroundStyle(Ink.Data.lifting)
            Text(trainingValue).font(.largeTitle.weight(.medium).monospacedDigit()).tracking(-1.1)
            Text(trainingNote).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          }.frame(
            maxWidth: .infinity, alignment: dynamicSize.isAccessibilitySize ? .leading : .trailing)
        }
      }.buttonStyle(.plain).font(TypeStyle.filter).lineLimit(2).minimumScaleFactor(0.65)
      if days.count >= 28 && chosen == nil { change }
      if days.count > 31 {
        comparison
      } else if !days.isEmpty {
        if days.count <= 7 { weekView } else { monthView }
        stageKey
        if !legend.isEmpty { key(legend, colors: legend.map(Ink.Data.movement)) }
      }
      let missing = days.filter { $0.slept == 0 }.count
      if missing > 0 {
        HStack(spacing: Measure.tight) {
          if days.count > 7 && days.count <= 31 {
            Circle().stroke(lineWidth: 1).frame(width: 6, height: 6)
          }
          Text("\(missing) \(missing == 1 ? "night" : "nights") without a record counted as 0h.")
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
      + (showSteps ? ", \(steps) steps" : "")
  }
  private func key(_ labels: [String], colors: [Color]) -> some View {
    ViewThatFits {
      HStack(spacing: 13) { keys(labels, colors) }.fixedSize()
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 95))]) { keys(labels, colors) }
    }.font(.caption).foregroundStyle(Ink.secondary)
  }
  private func keys(_ labels: [String], _ colors: [Color]) -> some View {
    ForEach(labels.indices, id: \.self) { i in
      HStack(spacing: 5) {
        Circle().fill(colors[i]).frame(width: 7, height: 7)
        Text(labels[i])
      }
    }
  }
  @ViewBuilder private var change: some View {
    let n = yearly ? 30 : 7
    if let delta = HealthPeriod.change(days, length: n) {
      let amount = healthDuration(Double(abs(delta)) * 60)
      let difference = delta == 0 ? "Unchanged" : amount + (delta < 0 ? " less" : " more")
      Text("\(difference) sleep per night in the last \(n) days vs the previous \(n).")
        .font(TypeStyle.detail).frame(maxWidth: .infinity, alignment: .leading)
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
            Text(label).frame(width: large ? nil : 63, alignment: .leading)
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
              Text(
                hasTraining ? "\(period.trained)/\(count)" + (large ? " days trained" : "") : "—")
              if hasTraining {
                Canvas { context, size in
                  if yearly {
                    let track = CGRect(x: 0, y: 1, width: size.width, height: 6)
                    let width = size.width * CGFloat(period.trained) / CGFloat(count)
                    let fill = CGRect(x: 0, y: 1, width: width, height: 6)
                    context.fill(
                      Path(roundedRect: track, cornerRadius: 2), with: .color(Ink.outline))
                    context.fill(
                      Path(roundedRect: fill, cornerRadius: 2), with: .color(Ink.Data.lifting))
                    return
                  }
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
              + (hasTraining ? ", trained \(period.trained) of \(count) days" : "")
              + (showSteps ? ", \(steps) steps per day" : ""))
        Divider()
      }
      if mean != nil {
        Text(
          "The white tick marks your nightly average for this range."
            + (hasTraining
              ? (yearly
                ? " Gold shows the share of days you trained."
                : " Each gold mark is a training day.") : "")
        )
        .font(.caption).foregroundStyle(Ink.secondary).padding(.top, 8)
      }
    }
  }
  private var stageKey: some View {
    let present = Set(days.flatMap { $0.sleep.map(\.stage) })
    let stages = [SleepPart.Stage.deep, .core, .rem, .awake, .unspecified].filter(present.contains)
    return key(stages.map(\.title), colors: stages.map(Ink.Data.stage))
  }

  private var monthView: some View {
    let weeks = HealthPeriod.groups(days, monthly: false)
    let hasTraining = self.hasTraining
    let full = days.count == 28
    let clockHeight: CGFloat = dynamicSize.isAccessibilitySize ? 252 : 206
    let gutter: CGFloat = dynamicSize.isAccessibilitySize ? 42 : 29
    return VStack(spacing: Measure.gap) {
      if full {
        HStack(spacing: 0) {
          Image(systemName: "moon.fill").foregroundStyle(Ink.Data.sleep).frame(width: gutter)
          ForEach(weeks) { week in
            VStack(spacing: Measure.tight) {
              Text(week.id.formatted(.dateTime.day().month())).foregroundStyle(Ink.secondary)
              Text(healthDuration(week.sleep)).foregroundStyle(Ink.Data.sleep).fontWeight(.medium)
            }.frame(maxWidth: .infinity)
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
          VStack(spacing: 0) {
            ForEach(0..<5, id: \.self) { i in
              if i != 0 { Spacer() }
              Text(["18", "00", "06", "12", "18"][i])
            }
          }.foregroundStyle(Ink.secondary).frame(height: clockHeight)
          Image(systemName: "dumbbell").foregroundStyle(Ink.Data.lifting).frame(height: 38)
        }.frame(width: gutter, alignment: .leading)
        Canvas { context, size in
          let w = size.width / CGFloat(days.count)
          let h = clockHeight - 16
          func line(_ a: CGPoint, _ b: CGPoint, weight: Double) {
            let path = Path { p in
              p.move(to: a)
              p.addLine(to: b)
            }
            context.stroke(path, with: .color(Ink.primary.opacity(weight)), lineWidth: Measure.rule)
          }
          for i in 0...4 {
            let y = 8 + h * CGFloat(i) / 4
            line(.init(x: 0, y: y), .init(x: size.width, y: y), weight: i == 1 ? 0.28 : 0.12)
          }
          for (i, day) in days.enumerated() {
            let x = w * CGFloat(i)
            if i % 7 == 0 && full && i > 0 {
              line(.init(x: x, y: 0), .init(x: x, y: size.height), weight: 0.18)
            }
            if day.id == selection {
              context.fill(
                Path(
                  roundedRect: CGRect(x: x, y: 0, width: w, height: size.height), cornerRadius: 4),
                with: .color(Ink.primary.opacity(0.20)))
            }
            let width = min(19, w * 0.74)
            let centre = x + w / 2
            for part in day.sleep {
              let start = day.clockHour(part.start)
              let end = day.clockHour(part.end)
              let y = 8 + h * start / 24
              let length = max(part.stage == .awake ? 1 : 0.6, h * (end - start) / 24)
              let rect = CGRect(x: centre - width / 2, y: y, width: width, height: length)
              context.fill(Path(rect), with: .color(Ink.Data.stage(part.stage)))
            }
            if day.slept == 0 {
              let dot = CGRect(x: centre - 2.5, y: clockHeight / 2 - 2.5, width: 5, height: 5)
              context.stroke(Path(ellipseIn: dot), with: .color(Ink.secondary), lineWidth: 1)
            }
            let types = Set(
              day.training.map { ["Strength", "Running"].contains($0.name) ? $0.name : "Other" })
            let diameter = min(8, w * 0.7)
            let slots = ["Strength", "Running", "Other"].filter(types.contains)
            let y = clockHeight + 19
            if slots.isEmpty && hasTraining {
              context.fill(
                Path(ellipseIn: CGRect(x: centre - 1.5, y: y - 1.5, width: 3, height: 3)),
                with: .color(Ink.outline))
            }
            for (j, name) in slots.enumerated() {
              let offset = (CGFloat(j) - CGFloat(slots.count - 1) / 2) * (diameter + 1)
              let dot = CGRect(
                x: centre - diameter / 2, y: y + offset - diameter / 2, width: diameter,
                height: diameter)
              context.fill(Path(ellipseIn: dot), with: .color(Ink.Data.movement(name)))
            }
          }
        }.frame(height: clockHeight + 38)
      }
      if full && hasTraining {
        HStack(spacing: 0) {
          Color.clear.frame(width: gutter, height: 1)
          ForEach(weeks) { week in
            Text(
              dynamicSize.isAccessibilitySize
                ? "\(week.trained)/7" : "\(week.trained) \(week.trained == 1 ? "day" : "days")"
            )
            .frame(maxWidth: .infinity)
          }
        }.foregroundStyle(Ink.secondary)
      }
      if showSteps {
        HStack(spacing: 0) {
          Image(systemName: "figure.walk").frame(width: gutter)
          if full {
            ForEach(weeks) { week in
              Text(compactSteps(week.days.mean(\.steps))).frame(maxWidth: .infinity)
            }
          } else {
            Text("Steps per day")
            Spacer()
            Text(compactSteps(days.mean(\.steps)))
          }
        }.foregroundStyle(Ink.Data.steps)
      }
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

  private func compactSteps(_ value: Double?) -> String {
    value.map { Int($0.rounded()).formatted(.number.notation(.compactName)) } ?? "—"
  }
  private var weekView: some View {
    VStack(spacing: 0) {
      HStack {
        Color.clear.frame(width: 58, height: 1)
        HStack(spacing: 0) {
          ForEach(["18", "00", "06", "12", "18 ", "24"], id: \.self) { t in
            if t != "18" { Spacer(minLength: 1) }
            Text(t)
          }
        }
        if showSteps { Text("Steps").frame(width: 50, alignment: .trailing) }
      }.font(.caption2).foregroundStyle(Ink.secondary)
      VStack(spacing: 0) {
        ForEach(days) { d in
          Button {
            selection = selection == d.id ? nil : d.id
          } label: {
            HStack {
              Text(d.id.formatted(.dateTime.weekday(.abbreviated).day())).frame(
                width: 58, alignment: .leading
              ).minimumScaleFactor(0.6)
                .overlay(alignment: .bottomLeading) {
                  if d.training.contains(where: { $0.start == nil }) {
                    Circle().fill(Ink.Data.lifting).frame(width: 6, height: 6).offset(y: 7)
                  }
                }
              Canvas { ctx, size in
                func band(_ start: Date, _ end: Date, _ color: Color, training: Bool = false) {
                  let x = d.clockHour(start) * size.width / 30
                  let width = max(
                    training ? 3 : 1, (d.clockHour(end) - d.clockHour(start)) * size.width / 30)
                  ctx.fill(
                    Path(
                      roundedRect: CGRect(
                        x: x, y: training ? 14 : 0, width: width,
                        height: training ? 10 : size.height),
                      cornerRadius: 1.5), with: .color(color))
                }
                for part in d.sleep { band(part.start, part.end, Ink.Data.stage(part.stage)) }
                for move in d.training {
                  if let t = move.start {
                    band(
                      t, t.addingTimeInterval(move.seconds), Ink.Data.movement(move.name),
                      training: true)
                  }
                }
              }.frame(height: 24).background(Ink.quietControl).clipShape(.rect(cornerRadius: 6))
                .overlay(alignment: .leading) {
                  if d.slept == 0 { Text("  0h").foregroundStyle(Ink.secondary) }
                }
              if showSteps {
                Text(d.steps.map { Int($0).formatted(.number.notation(.compactName)) } ?? "—")
                  .foregroundStyle(Ink.Data.steps).frame(width: 50, alignment: .trailing)
              }
            }.font(.caption).lineLimit(1).frame(minHeight: 44).contentShape(Rectangle())
          }.buttonStyle(.plain).background(
            selection == d.id ? Ink.quietControl : .clear, in: .rect(cornerRadius: 10)
          )
          .accessibilityLabel(summary(d))
          .accessibilityAddTraits(selection == d.id ? .isSelected : [])
        }
      }
    }
  }
}
