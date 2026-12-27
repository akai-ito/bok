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
      .onAppear {
        if !reduce {
          withAnimation(Rhythm.shimmer) {
            progress = 1.6
          }
        }
      }
      .accessibilityLabel(title)
  }
}

struct CheckRow: View {
  let label: String
  let quantity: String?
  let selected: Bool
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 11) {
      Image(systemName: selected ? "checkmark.circle.fill" : "circle")
        .font(.system(size: 21, weight: .regular))
        .foregroundStyle(selected ? Ink.primary : Ink.outline)
        .contentTransition(.symbolEffect(.replace))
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
  var body: some View {
    Text(title).font(.subheadline.weight(.medium))
      .foregroundStyle(selected ? Ink.canvas : Ink.primary)
      .padding(.horizontal, 15).frame(minHeight: 34)
      .background(selected ? Ink.primary : Color.white.opacity(0.08), in: Capsule())
      .frame(minHeight: Measure.hit).contentShape(Rectangle())
  }
}
