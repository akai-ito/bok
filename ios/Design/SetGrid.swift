import SwiftUI

struct SetGrid: View {
  let exercises: [String]
  let rounds: Int
  let value: (String, Int) -> String?
  let select: (String, Int) -> Void
  @Environment(\.dynamicTypeSize) private var size
  var body: some View {
    let columns = size.isAccessibilitySize ? 1 : 3
    let range = max(1, rounds - columns + 1)...max(columns, rounds)
    Grid(horizontalSpacing: 8, verticalSpacing: 12) {
      GridRow {
        Text("Round").frame(maxWidth: .infinity, alignment: .leading)
        ForEach(range, id: \.self) { i in
          Text(String(i)).foregroundStyle(i == rounds ? Ink.primary : Ink.secondary)
        }
      }.font(TypeStyle.caption)
      ForEach(exercises, id: \.self) { name in
        GridRow {
          Text(name).font(TypeStyle.label).frame(maxWidth: .infinity, alignment: .leading)
          ForEach(range, id: \.self) { i in
            let text = value(name, i)
            Button {
              select(name, i)
            } label: {
              Group {
                if let text {
                  Text(text).font(TypeStyle.label.monospacedDigit()).minimumScaleFactor(0.6)
                    .lineLimit(1)
                } else if i <= rounds {
                  Image(systemName: "plus").foregroundStyle(Ink.Data.lifting)
                } else {
                  Text("·").foregroundStyle(Ink.secondary)
                }
              }.frame(width: 52, height: 46)
                .background(
                  i > rounds
                    ? Color.clear : text == nil ? Ink.Data.lifting.opacity(0.12) : Ink.raised,
                  in: .rect(cornerRadius: 14))
            }.buttonStyle(.plain).disabled(i > rounds).accessibilityLabel("\(name), round \(i)")
              .accessibilityValue(text ?? "Empty")
          }
        }
      }
    }
  }
}
