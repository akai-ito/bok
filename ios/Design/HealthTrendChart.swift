import Charts
import ParallaxLogic
import SwiftUI

struct HealthTrendChart: View {
  let days: [HealthDay]
  let field: KeyPath<HealthDay, Double?>
  let unit: String
  let color: Color
  var compact = false
  @State private var cursor: Date?
  @State private var expanded = false
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let trend = HealthTrend(days, field: field)
    if let latest = trend.readings.last, let average = trend.average {
      if compact {
        graph(trend, selected: nil)
          .chartXAxis(.hidden).chartYAxis(.hidden).accessibilityHidden(true)
      } else {
        let focus = cursor.flatMap { date in
          trend.points.min {
            abs($0.id.timeIntervalSince(date)) < abs($1.id.timeIntervalSince(date))
          }
        }
        let heart = field == \HealthDay.pulse
        VStack(alignment: .leading, spacing: Measure.content) {
          VStack(alignment: .leading, spacing: Measure.tight) {
            Text(focus.map { caption($0) } ?? (heart ? "Average" : "Latest · " + caption(latest)))
              .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            HStack(alignment: .firstTextBaseline) {
              Text(number(focus?.value ?? (heart ? average : latest.value)))
                .font(.largeTitle.weight(.medium).monospacedDigit())
              Text(unit).font(TypeStyle.label).foregroundStyle(color)
            }
          }
          graph(trend, selected: focus)
            .chartYAxis {
              AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) {
                AxisGridLine(stroke: StrokeStyle(lineWidth: Measure.rule, dash: [3, 4]))
                  .foregroundStyle(Ink.secondary.opacity(0.3))
                AxisValueLabel().foregroundStyle(Ink.secondary)
              }
            }
            .chartXAxis {
              AxisMarks(values: .automatic(desiredCount: typeSize.isAccessibilitySize ? 2 : 4)) {
                if days.count > 90 {
                  AxisValueLabel(format: .dateTime.month(.abbreviated))
                } else {
                  AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
              }
            }
            .chartXSelection(value: $cursor)
            .frame(height: 214)
          Text(trend.interval).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          Divider()
          if heart {
            LabeledContent("Latest · " + caption(latest), value: number(latest.value))
          } else {
            LabeledContent("Average", value: number(average))
          }
          if let low = trend.readings.map(\.value).min(),
            let high = trend.readings.map(\.value).max(), low != high
          {
            LabeledContent("Range", value: number(low) + " – " + number(high))
          }
          Divider()
          DisclosureGroup(isExpanded: $expanded) {
            LazyVStack(spacing: Measure.inset) {
              ForEach(trend.readings.reversed()) { point in
                LabeledContent(
                  point.start.formatted(date: .abbreviated, time: .omitted),
                  value: number(point.value) + " " + unit)
              }
            }.padding(.vertical, Measure.inset).font(TypeStyle.detail)
          } label: {
            Text("All readings (\(trend.readings.count))").frame(minHeight: Measure.hit)
          }.tint(Ink.secondary)
        }.monospacedDigit()
      }
    } else if !compact {
      Text("No readings in this period. Check access in Health.")
    }
  }

  private func number(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...1)))
  }

  private func caption(_ point: HealthTrend.Point) -> String {
    if point.start == point.end { return point.start.formatted(date: .abbreviated, time: .omitted) }
    return "Average · " + (point.start..<point.end).formatted(.interval.day().month(.abbreviated))
  }

  private func graph(_ trend: HealthTrend, selected: HealthTrend.Point?) -> some View {
    let values = trend.points.map(\.value)
    let low = values.min() ?? 0
    let high = values.max() ?? 0
    let margin = max(field == \HealthDay.pulse ? 2 : 0.5, (high - low) * 0.18)
    let floor = low - margin
    return Chart {
      ForEach(trend.points) { point in
        if !compact {
          AreaMark(
            x: .value("Date", point.id), yStart: .value("Base", floor),
            yEnd: .value(unit, point.value)
          )
          .interpolationMethod(.monotone)
          .foregroundStyle(
            LinearGradient(
              colors: [color.opacity(0.23), color.opacity(0)], startPoint: .top, endPoint: .bottom)
          )
          .accessibilityHidden(true)
        }
        LineMark(x: .value("Date", point.id), y: .value(unit, point.value))
          .interpolationMethod(.monotone).foregroundStyle(color)
          .lineStyle(StrokeStyle(lineWidth: compact ? 1.6 : 2.4, lineCap: .round, lineJoin: .round))
          .accessibilityLabel(caption(point)).accessibilityValue(number(point.value) + " " + unit)
      }
      if let selected {
        RuleMark(x: .value("Selected", selected.id)).foregroundStyle(Ink.secondary.opacity(0.55))
          .accessibilityHidden(true)
      }
      if let point = selected ?? trend.points.last {
        PointMark(x: .value("Date", point.id), y: .value(unit, point.value))
          .symbolSize(compact ? 16 : 65).foregroundStyle(color).accessibilityHidden(true)
      }
    }
    .chartXScale(
      domain: days.first!.id...days.last!.id, range: .plotDimension(padding: compact ? 3 : 7)
    )
    .chartYScale(domain: floor...(high + margin))
  }
}
