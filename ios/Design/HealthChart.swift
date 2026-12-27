import ParallaxLogic
import SwiftUI

extension Ink.Data {
  static let lifting = Color(red: 1, green: 0.71, blue: 0.50)
  static let running = InkRole.sage.color
  static let steps = Color(red: 0.52, green: 0.8, blue: 0.94)
  static let pulse = InkRole.rose.color
  static func stage(_ value: SleepPart.Stage) -> Color {
    switch value {
    case .deep: Color(red: 0.43, green: 0.37, blue: 0.77)
    case .rem: Color(red: 0.89, green: 0.81, blue: 1)
    case .awake: lifting
    case .core: Color(red: 0.66, green: 0.56, blue: 0.93)
    case .unspecified: sleep
    }
  }
  static func movement(_ name: String) -> Color {
    switch name {
    case "Strength": lifting
    case "Running": running
    case "Walking": steps
    default: cycling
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
  private var chosen: HealthDay? { days.first { $0.id == selection } }
  private var shown: [HealthDay] { chosen.map { [$0] } ?? days }
  @Environment(\.dynamicTypeSize) private var dynamicSize
  private var week: Bool { days.count == 7 }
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
      if week {
        weekView
        key(
          ["Deep", "Core", "REM", "Awake"],
          colors: [.deep, .core, .rem, .awake].map(Ink.Data.stage))
        if !legend.isEmpty { key(legend, colors: legend.map(Ink.Data.movement)) }
      } else if !days.isEmpty {
        mirrored
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(showSteps ? "Sleep, training and steps" : "Sleep and training")
          .accessibilityAction(named: "Clear selection") { selection = nil }
          .accessibilityValue(chosen.map { summary($0) } ?? "Select a day")
          .accessibilityAdjustableAction { direction in
            let i =
              days.firstIndex { $0.id == selection } ?? (direction == .increment ? -1 : days.count)
            selection = days[min(days.count - 1, max(0, i + (direction == .increment ? 1 : -1)))].id
          }
        key(
          ["Sleep"] + legend + (showSteps ? ["Steps"] : []),
          colors: [Ink.Data.sleep] + legend.map(Ink.Data.movement)
            + (showSteps ? [Ink.Data.steps] : []))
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
  private var groups: [[HealthDay]] {
    let n = yearly ? 7 : 1
    return stride(from: 0, to: days.count, by: n).map { Array(days[$0..<min($0 + n, days.count)]) }
  }
  private var mirrored: some View {
    let groups = groups
    let stepSpace: CGFloat = dynamicSize.isAccessibilitySize ? 65 : 0
    let peakSleep = max(36000, groups.compactMap { $0.mean(\.slept) }.max() ?? 0)
    let peakSteps = max(10000, groups.compactMap { $0.mean(\.steps) }.max() ?? 0)
    let peakTraining = max(
      4500, groups.map { $0.reduce(0.0) { $0 + $1.seconds } / Double($0.count) }.max() ?? 0)
    return VStack(spacing: 6) {
      Canvas { context, size in
        let w = size.width / CGFloat(groups.count)
        for y in [16.0, 65, 114, 166] {
          let line = Path { p in
            p.move(to: .init(x: 0, y: y))
            p.addLine(to: .init(x: size.width, y: y))
          }
          context.stroke(
            line, with: .color(Ink.primary.opacity(y == 114 ? 0.18 : 0.09)),
            style: StrokeStyle(lineWidth: 0.75, dash: y == 114 ? [] : [3, 4]))
        }
        for (i, group) in groups.enumerated() {
          let x = w * (CGFloat(i) + 0.5)
          let hit = group.contains { $0.id == selection }
          let width = w * (w > 6 ? 0.73 : 0.77)
          var layer = context
          if selection != nil && !hit { layer.opacity = 0.50 }
          if hit {
            layer.fill(
              Path(
                roundedRect: CGRect(x: x - w / 2, y: 0, width: w, height: size.height),
                cornerRadius: 5), with: .color(.white.opacity(0.16)))
          }
          func mark(_ y: Double, _ height: Double, _ color: Color) {
            let rect = CGRect(x: x - width / 2, y: y, width: width, height: height)
            layer.fill(
              Path(roundedRect: rect, cornerRadius: min(width / 2, height / 2)),
              with: .linearGradient(
                Gradient(colors: [color, color.opacity(0.78)]), startPoint: .init(x: x, y: y),
                endPoint: .init(x: x, y: y + height)))
          }
          if let sleep = group.mean(\.slept) {
            let h = max(3, 108 * sleep / peakSleep)
            mark(112 - h, h, sleep == 0 ? Ink.outline : Ink.Data.sleep)
          }
          var y = 116.0
          for move in group.flatMap(\.training) {
            let h = move.seconds * 72 / peakTraining / Double(group.count)
            if h > 0 {
              mark(y, max(1, h), Ink.Data.movement(move.name))
              y += h
            }
          }
          if showSteps, let steps = group.mean(\.steps) {
            let h = max(2, steps * 48 / peakSteps)
            mark(size.height - h, h, Ink.Data.steps)
          }
        }
      }.frame(height: showSteps ? 274 + stepSpace : 190).overlay(alignment: .top) {
        if showSteps {
          HStack {
            Label("Steps", systemImage: "figure.walk").foregroundStyle(Ink.Data.steps)
            Spacer()
            Text(shown.mean(\.steps).map { Int($0.rounded()).formatted() } ?? "—").monospacedDigit()
            if selection == nil { Text("daily avg").foregroundStyle(Ink.secondary) }
          }.font(.caption).padding(.top, 196)
        }
      }
      HStack {
        ForEach(dynamicSize.isAccessibilitySize ? [0, 2, 4] : [0, 1, 2, 3, 4], id: \.self) { i in
          if i != 0 { Spacer(minLength: 3) }
          let date = days[min(days.count - 1, i * days.count / 4)].id
          Text(yearly ? date.formatted(.dateTime.month()) : date.formatted(.dateTime.day().month()))
            .lineLimit(1).minimumScaleFactor(0.7)
        }
      }.font(.caption2).foregroundStyle(Ink.secondary)
    }.overlay {
      GeometryReader { proxy in
        let hit: (CGFloat, Bool) -> Void = { x, tap in
          let index = min(
            groups.count - 1, max(0, Int(x * CGFloat(groups.count) / max(1, proxy.size.width))))
          let group = groups[index]
          selection = tap && group.contains { $0.id == selection } ? nil : group[group.count / 2].id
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
              Canvas { ctx, size in
                let cal = Calendar.current
                func band(_ start: Date, _ end: Date, _ color: Color) {
                  let previous = cal.date(byAdding: .day, value: -1, to: d.id)!
                  let axis = cal.date(bySettingHour: 18, minute: 0, second: 0, of: previous)!
                  let span = cal.date(byAdding: .day, value: 1, to: d.id)!.timeIntervalSince(axis)
                  let x = start.timeIntervalSince(axis) * size.width / span
                  let width = max(1, end.timeIntervalSince(start) * size.width / span)
                  ctx.fill(
                    Path(
                      roundedRect: CGRect(x: x, y: 0, width: width, height: size.height),
                      cornerRadius: 1.5), with: .color(color))
                }
                for part in d.sleep { band(part.start, part.end, Ink.Data.stage(part.stage)) }
                for move in d.moves {
                  if let t = move.start {
                    band(t, t.addingTimeInterval(move.seconds), Ink.Data.movement(move.name))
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
