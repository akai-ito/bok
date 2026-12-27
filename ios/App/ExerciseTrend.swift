import SwiftUI

struct ExerciseTrend: View {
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
