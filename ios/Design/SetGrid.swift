import SwiftUI

struct SetGrid: View {
  let exercises: [String]
  let rounds: Int
  let value: (String, Int) -> String?
  let select: (String, Int) -> Void
  @Environment(\.dynamicTypeSize) private var size
  @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 46
  @ScaledMetric(relativeTo: .caption) private var headerHeight: CGFloat = 22
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    let columns = size.isAccessibilitySize ? 1 : 3
    let width: CGFloat = size.isAccessibilitySize ? 96 : 52
    let gap = Measure.gap
    let height = max(Measure.hit, rowHeight)
    HStack(alignment: .top, spacing: gap) {
      VStack(alignment: .leading, spacing: Measure.inset) {
        HStack(spacing: Measure.tight) {
          Text("Round").font(TypeStyle.caption)
          if rounds > columns {
            Image(systemName: "arrow.left.and.right").font(.caption).foregroundStyle(Ink.secondary)
              .accessibilityHidden(true)
          }
        }.frame(height: headerHeight)
        ForEach(exercises, id: \.self) { name in
          Text(name).font(TypeStyle.label).lineLimit(2).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
        }
      }
      ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          LazyHStack(spacing: gap) {
            ForEach(1...max(columns, rounds), id: \.self) { i in
              VStack(spacing: Measure.inset) {
                Text(String(i)).font(TypeStyle.caption).foregroundStyle(
                  i == rounds ? Ink.primary : Ink.secondary
                )
                .frame(height: headerHeight)
                ForEach(exercises, id: \.self) { name in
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
                    }.frame(width: width, height: height)
                      .background(
                        i > rounds
                          ? Color.clear : text == nil ? Ink.Data.lifting.opacity(0.12) : Ink.raised,
                        in: .rect(cornerRadius: 14))
                  }.buttonStyle(.plain).disabled(i > rounds).accessibilityLabel(
                    "\(name), round \(i)"
                  )
                  .accessibilityValue(text ?? "Empty")
                }
              }.id(i)
            }
          }.scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .defaultScrollAnchor(.trailing, for: .initialOffset)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(
          width: CGFloat(columns) * (width + gap) - gap,
          height: headerHeight + CGFloat(exercises.count) * (height + Measure.inset)
        )
        .accessibilityIdentifier("Workout rounds")
        .onChange(of: rounds) { _, next in
          withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo(next, anchor: .trailing) }
        }
      }
    }
  }
}
