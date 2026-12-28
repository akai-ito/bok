import ParallaxLogic
import SwiftUI

struct AnswerTable: View {
  let table: ReplyTable
  var format: (AttributedString) -> AttributedString = { $0 }
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .callout) private var characterWidth: CGFloat = 9

  var body: some View {
    Group {
      if table.headings.count == 2 && !typeSize.isAccessibilitySize {
        rows(widths: nil)
      } else {
        // Inside a horizontal scroll view the proposed width is unbounded.
        // Use one width per column and let the tallest wrapped cell size each row.
        let widths = table.headings.indices.map { i in
          let longest = table.rows.reduce(table.headings[i].characters.count) {
            max($0, $1[i].characters.count)
          }
          return CGFloat(min(24, max(8, longest + 1))) * characterWidth
        }
        ScrollView(.horizontal) { rows(widths: widths) }
      }
    }
    .font(.callout).monospacedDigit()
    .padding(.vertical, Measure.gap)
  }

  private func rows(widths: [CGFloat]?) -> some View {
    VStack(alignment: .leading, spacing: Measure.inset) {
      fields(table.headings, widths: widths, heading: true)
        .fontWeight(.semibold)
        .accessibilityAddTraits(.isHeader)
      ForEach(table.rows.indices, id: \.self) { index in
        Divider()
        fields(table.rows[index], widths: widths)
          .accessibilityElement(children: .combine)
          .accessibilityLabel(
            zip(table.headings, table.rows[index]).map {
              "\(String($0.characters)) \(String($1.characters))"
            }.joined(separator: ", "))
      }
    }
  }

  private func fields(_ cells: [AttributedString], widths: [CGFloat]?, heading: Bool = false) -> some View {
    HStack(alignment: .top, spacing: Measure.content) {
      ForEach(cells.indices, id: \.self) { i in
        SelectablePassage(format(cells[i]), style: .callout, spacing: 3, bold: heading)
          .fixedSize(horizontal: false, vertical: true)
          .frame(width: widths?[i], alignment: .leading)
          .frame(maxWidth: widths == nil ? .infinity : nil, alignment: .leading)
      }
    }
  }
}
