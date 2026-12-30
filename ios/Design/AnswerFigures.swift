import Charts
import SwiftUI

extension AnswerProgram.Element {
  var formattedAmount: String {
    let number =
      readout ?? (value ?? 0).formatted(.number.precision(.fractionLength(0...3)))
    guard let unit, !unit.isEmpty else { return number }
    return number + (unit.first?.isLetter == true ? " " : "") + unit
  }
}

extension AnswerElement {
  var display: String { node.formattedAmount }
  private var ratio: Double {
    let base = node.min ?? 0
    return min(1, max(0, ((node.value ?? 0) - base) / max(0.000001, (node.max ?? 100) - base)))
  }
  @ViewBuilder var dataView: some View {
    switch node.tag {
    case "Ring":
      HStack {
        Gauge(value: ratio) {
          Text(node.text)
        } currentValueLabel: {
          Text(display).font(.caption2)
        }
        .gaugeStyle(.accessoryCircular).tint(node.color)
        Text(node.text).font(TypeStyle.detail)
      }
    case "Gauge":
      Gauge(value: ratio) {
        Text(node.text)
      } currentValueLabel: {
        Text(display)
      }.tint(node.color)
    case "Fraction":
      Text(display + " / " + (node.max ?? 100).formatted()).monospacedDigit().font(TypeStyle.label)
    case "Delta":
      let direction =
        (node.value ?? 0) > 0
        ? "arrow.up.right" : (node.value ?? 0) == 0 ? "arrow.right" : "arrow.down.right"
      Label(node.text + "  " + display, systemImage: direction).monospacedDigit().foregroundStyle(
        node.color)
    case "Metric":
      MeasureReadout(label: node.text, amount: display, ink: node.color)
    case "Table", "Heatmap":
      cells
    case "Scatter", "BarChart", "LineChart", "Sparkline", "AreaChart", "Donut": plot
    default:
      Text("Unsupported answer element · " + node.tag).font(.footnote).foregroundStyle(Ink.warning)
    }
  }
  @ViewBuilder private var cells: some View {
    let rows = node.rows ?? []
    let heat = node.tag == "Heatmap"
    let numbers = rows.flatMap { $0 }.compactMap { Double($0) }.filter(\.isFinite)
    let highest = numbers.max() ?? 1
    let lowest = numbers.min() ?? 0
    if heat { Text(node.text).font(TypeStyle.label) }
    ScrollView(.horizontal) {
      Grid(alignment: .leading, horizontalSpacing: heat ? 3 : 20, verticalSpacing: heat ? 3 : 10) {
        if let headings = node.headers {
          GridRow {
            ForEach(headings.indices, id: \.self) { i in
              Text(headings[i]).font(.caption).foregroundStyle(Ink.secondary)
            }
          }
        }
        ForEach(rows.indices, id: \.self) { i in
          GridRow {
            ForEach(rows[i].indices, id: \.self) { j in
              let text = rows[i][j]
              if heat {
                let value = Double(text) ?? lowest
                let alpha = (value - lowest) / max(highest - lowest, 0.001)
                Text(text).frame(minWidth: 36, minHeight: 32).background(
                  Ink.accent.opacity(alpha.isFinite ? 0.08 + 0.45 * alpha : 0),
                  in: .rect(cornerRadius: 5)
                )
                .accessibilityLabel("Row \(i+1), column \(j+1), \(text)")
              } else {
                Text(verbatim: text).fixedSize()
              }
            }
          }
        }
      }.font(.callout.monospacedDigit())
    }.scrollBounceBehavior(.basedOnSize)
  }
  @ViewBuilder private var plot: some View {
    let values = node.values ?? []
    let points = node.points ?? []
    let labels = node.labels ?? []
    let small = node.tag == "Sparkline"
    VStack(alignment: .leading, spacing: 8) {
      if !node.text.isEmpty { Text(node.text).font(TypeStyle.label) }
      Chart {
        if node.tag == "Scatter" {
          ForEach(points.indices, id: \.self) { i in
            PointMark(x: .value("X", points[i][0]), y: .value("Y", points[i][1])).foregroundStyle(
              Ink.accent)
          }
        } else {
          ForEach(values.indices, id: \.self) { i in
            let name = labels.indices.contains(i) ? labels[i] : String(i + 1)
            let x = PlottableValue.value("Item", name)
            let y = PlottableValue.value("Value", values[i])
            switch node.tag {
            case "BarChart": BarMark(x: x, y: y).cornerRadius(4).foregroundStyle(Ink.accent)
            case "AreaChart":
              AreaMark(x: x, y: y).foregroundStyle(Ink.accent.opacity(0.18))
              LineMark(x: x, y: y).foregroundStyle(Ink.accent)
            case "Donut":
              SectorMark(angle: y, innerRadius: .ratio(0.72), angularInset: 1).foregroundStyle(
                by: .value("Item", name))
            default: LineMark(x: x, y: y).foregroundStyle(Ink.accent)
            }
          }
        }
      }.chartXAxis(small ? .hidden : .automatic).chartYAxis(small ? .hidden : .automatic)
        .chartForegroundStyleScale(range: [
          Ink.accent, Ink.Figure.gold, Ink.Figure.rose, Ink.Figure.blue, Ink.Figure.muted,
        ])
        .frame(height: small ? 45 : 186)
    }
  }

  var illustration: some View {
    let width = node.width ?? 300
    let height = node.height ?? 160
    return Canvas { context, size in
      let scale = min(size.width / width, size.height / height)
      context.translateBy(
        x: (size.width - width * scale) / 2, y: (size.height - height * scale) / 2)
      context.scaleBy(x: scale, y: scale)
      for mark in node.children { draw(mark, in: &context) }
    }.aspectRatio(min(4, max(0.25, width / height)), contentMode: .fit)
      .accessibilityElement().accessibilityLabel(node.text)
  }

  private func draw(_ m: AnswerProgram.Element, in ctx: inout GraphicsContext) {
    let color = GraphicsContext.Shading.color(m.color)
    let origin = CGPoint(x: m.x ?? 0, y: m.y ?? 0)
    let center = CGPoint(x: m.cx ?? 0, y: m.cy ?? 0)
    let first = CGPoint(x: m.x1 ?? 0, y: m.y1 ?? 0)
    let last = CGPoint(x: m.x2 ?? 0, y: m.y2 ?? 0)
    var path = Path()
    switch m.tag {
    case "Rect":
      ctx.fill(
        Path(CGRect(origin: origin, size: CGSize(width: m.width ?? 0, height: m.height ?? 0))),
        with: color)
    case "Circle", "Dot", "Ellipse":
      let x = m.rx ?? m.r ?? 3
      let y = m.ry ?? m.r ?? 3
      let c = m.tag == "Dot" ? origin : center
      ctx.fill(
        Path(ellipseIn: CGRect(x: c.x - x, y: c.y - y, width: 2 * x, height: 2 * y)), with: color)
    case "Label":
      ctx.draw(Text(verbatim: m.text).font(.caption).foregroundColor(m.color), at: origin)
    case "Arc":
      path.addArc(
        center: center, radius: max(0, m.r ?? 0), startAngle: .degrees(m.start ?? 0),
        endAngle: .degrees(m.end ?? 360), clockwise: false)
    case "Polygon", "Polyline":
      path.addLines((m.points ?? []).map { CGPoint(x: $0[0], y: $0[1]) })
      if m.tag == "Polygon" {
        path.closeSubpath()
        ctx.fill(path, with: color)
        return
      }
    case "Curve":
      path.move(to: first)
      path.addQuadCurve(to: last, control: center)
    case "Arrow", "Line":
      path.move(to: first)
      path.addLine(to: last)
      if m.tag == "Arrow" {
        let angle = atan2(last.y - first.y, last.x - first.x)
        for a in [angle - 0.45, angle + 0.45] {
          path.move(to: last)
          path.addLine(to: CGPoint(x: last.x - 8 * cos(a), y: last.y - 8 * sin(a)))
        }
      }
    default: return
    }
    ctx.stroke(
      path, with: color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
  }
}
