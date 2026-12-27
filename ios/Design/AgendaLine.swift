import SwiftUI

struct AgendaLine: View {
  let title, time, location: String
  let tentative: Bool
  let overlap: Int
  let current: Bool
  @Environment(\.dynamicTypeSize) private var size
  var body: some View {
    let layout =
      size.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
      : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
    layout {
      Text(time.replacingOccurrences(of: " – ", with: size.isAccessibilitySize ? " – " : "\n"))
        .font(TypeStyle.detail.monospacedDigit()).foregroundStyle(
          current ? Ink.primary : Ink.secondary
        )
        .frame(minWidth: 58, alignment: .leading).fixedSize(
          horizontal: !size.isAccessibilitySize, vertical: true)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(TypeStyle.label)
        if !location.isEmpty {
          Text(location.hasPrefix("https://") ? "Video call" : location)
            .font(TypeStyle.caption).foregroundStyle(Ink.secondary).lineLimit(2)
        }
        if current { Label("Now", systemImage: "clock") }
        if tentative { Label("Tentative", systemImage: "circle.dashed") }
        if overlap > 0 { Label("\(overlap) min overlap", systemImage: "square.on.square") }
      }.font(TypeStyle.caption).frame(maxWidth: .infinity, alignment: .leading)
      if !size.isAccessibilitySize {
        Image(systemName: "chevron.right").glyph(11).foregroundStyle(.tertiary).padding(.top, 5)
      }
    }.padding(.vertical, 12).frame(minHeight: Measure.hit).contentShape(Rectangle())
      .multilineTextAlignment(.leading).accessibilityElement(children: .combine)
  }
}
