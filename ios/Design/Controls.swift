import SwiftUI

extension View {
  func tile() -> some View {
    background(Ink.surface, in: .rect(cornerRadius: Measure.cardRadius))
      .overlay(
        RoundedRectangle(cornerRadius: Measure.cardRadius).stroke(
          Ink.border, lineWidth: Measure.rule
        ).allowsHitTesting(
          false))
  }
  func roundGlass() -> some View { frame(width: Measure.hit, height: Measure.hit).glass(22) }
}
struct PreviewRow<Art: View>: View {
  let title, detail: String
  @ViewBuilder var art: () -> Art
  var body: some View {
    HStack(spacing: Measure.inset) {
      art().frame(width: Measure.artSize, height: Measure.artSize).clipShape(
        .rect(cornerRadius: Measure.artRadius)
      ).accessibilityHidden(
        true)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(TypeStyle.cardTitle).tracking(-0.25)
        Text(detail).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.padding(Measure.inset).multilineTextAlignment(.leading).tile()
  }
}

struct WorkingLabel: View {
  var title = "Working"
  @Environment(\.reducedMotion) private var reduce
  @State private var progress: CGFloat = -0.6
  var body: some View {
    Text(title).font(TypeStyle.detail).foregroundStyle(Ink.control)
      .overlay {
        if !reduce {
          LinearGradient(
            colors: [.clear, .white.opacity(0.85), .clear],
            startPoint: .init(x: progress - 0.45, y: 0.5),
            endPoint: .init(x: progress + 0.45, y: 0.5)
          )
          .mask(Text(title).font(TypeStyle.detail))
          .allowsHitTesting(false)
        }
      }
      .onChange(of: reduce, initial: true) { _, reduced in
        if reduced { progress = -0.6 } else { withAnimation(Rhythm.shimmer) { progress = 1.6 } }
      }
      .accessibilityLabel(title)
  }
}

struct CheckRow: View {
  let label: String
  @Environment(\.reducedMotion) private var reduce
  let quantity: String?
  let selected: Bool
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 11) {
      Image(systemName: selected ? "checkmark.circle.fill" : "circle")
        .font(.system(size: 21, weight: .regular))
        .foregroundStyle(selected ? Ink.primary : Ink.outline)
        .contentTransition(reduce ? .identity : .symbolEffect(.replace))
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          item.fixedSize()
          detail.fixedSize()
        }
        VStack(alignment: .leading, spacing: 4) {
          item
          detail
        }
      }
      Spacer(minLength: 0)
    }.frame(minHeight: Measure.hit).contentShape(Rectangle())
  }
  private var item: some View {
    Text(label).strikethrough(selected)
      .foregroundStyle(selected ? Ink.secondary : Ink.primary)
      .multilineTextAlignment(.leading)
  }
  @ViewBuilder private var detail: some View {
    if let quantity = quantity {
      Text(quantity).font(TypeStyle.detail).foregroundStyle(Ink.secondary).multilineTextAlignment(
        .leading)
    }
  }
}

struct ScopeLabel: View {
  let title: String
  let selected: Bool
  var symbol: String? = nil
  var highlight: Namespace.ID? = nil
  var body: some View {
    HStack(spacing: Measure.tight) {
      if let symbol {
        Image(systemName: selected ? "checkmark" : symbol).glyph(12).frame(width: 14)
          .accessibilityHidden(true)
      }
      Text(title).font(TypeStyle.filter).fixedSize(horizontal: true, vertical: true)
    }.foregroundStyle(selected ? Ink.canvas : Ink.primary)
      .padding(.horizontal, symbol == nil ? 15 : Measure.inset).padding(.vertical, 6).frame(
        minHeight: 34
      )
      .background {
        Capsule().fill(Ink.quietControl)
        if selected {
          if let highlight {
            Capsule().fill(Ink.primary).matchedGeometryEffect(id: "current", in: highlight)
          } else {
            Capsule().fill(Ink.primary)
          }
        }
      }
      .frame(minHeight: Measure.hit).contentShape(Rectangle())
  }
}

struct ScopeStrip: View {
  let values: [(String, String)]
  @Binding var selection: String
  @Namespace private var highlight
  @Environment(\.reducedMotion) private var reduce

  var body: some View {
    ScrollViewReader { reader in
      ScrollView(.horizontal) {
        HStack(spacing: Measure.gap) {
          ForEach(values, id: \.0) { value, title in
            Button {
              guard selection != value else { return }
              withAnimation(reduce ? nil : Rhythm.change(false)) {
                selection = value
                reader.scrollTo(value, anchor: .center)
              }
            } label: {
              ScopeLabel(
                title: title, selected: selection == value,
                highlight: reduce ? nil : highlight)
            }.id(value).buttonStyle(.plain)
              .accessibilityLabel(title).accessibilityIdentifier("Scope " + title)
              .accessibilityAddTraits(selection == value ? .isSelected : [])
          }
        }
      }.scrollIndicators(.hidden).sensoryFeedback(Feedback.selection, trigger: selection)
    }
  }
}
