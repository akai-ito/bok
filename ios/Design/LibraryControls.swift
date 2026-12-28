import SwiftUI

/// The same cover and navigation cards appear in the Library and Design Lab.
struct DiscoveryCover: View {
  let count: Int
  let topics: [String]
  let image: URL?
  @Environment(\.dynamicTypeSize) private var size
  @State private var photo: UIImage?

  private var subtitle: String {
    if topics.isEmpty { return "Explore a topic" }
    return topics.prefix(2).joined(separator: " · ")
  }

  var body: some View {
    HStack(alignment: .center, spacing: Measure.content) {
      VStack(alignment: .leading, spacing: Measure.gap) {
        HStack(spacing: Measure.gap) {
          Image(systemName: "sparkle.magnifyingglass").font(.title3)
          if count > 0 {
            Text(count == 1 ? "1 article" : "\(count) articles")
              .font(TypeStyle.filter.monospacedDigit())
          }
        }.foregroundStyle(Ink.Data.water)
        Spacer(minLength: Measure.content)
        HStack(spacing: Measure.gap) {
          Text("Discoveries").font(.title2.weight(.semibold))
          if !size.isAccessibilitySize {
            Image(systemName: "arrow.right").font(.body.weight(.medium))
          }
        }.foregroundStyle(Ink.primary)
        Text(verbatim: subtitle).font(TypeStyle.detail).lineSpacing(2)
          .foregroundStyle(Ink.passage).lineLimit(size.isAccessibilitySize ? nil : 2)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)

      if size < .xxLarge {
        ZStack {
          RoundedRectangle(cornerRadius: Measure.inset)
            .fill(Ink.Figure.blue.opacity(0.4)).rotationEffect(.degrees(-13)).offset(x: -14)
          RoundedRectangle(cornerRadius: Measure.inset)
            .fill(Ink.Figure.teal).rotationEffect(.degrees(-3)).offset(x: -6)
          RoundedRectangle(cornerRadius: Measure.inset)
            .fill(Ink.Figure.night)
            .overlay {
              if let photo {
                Image(uiImage: photo).resizable().scaledToFill()
              } else {
                Image(systemName: "safari.fill").font(.largeTitle).foregroundStyle(Ink.Figure.moon)
              }
            }
            .clipShape(.rect(cornerRadius: Measure.inset))
            .overlay(RoundedRectangle(cornerRadius: Measure.inset).strokeBorder(Ink.border))
            .rotationEffect(.degrees(9)).offset(x: 6)
        }
        .frame(width: 76, height: 108).padding(.leading, Measure.gap).padding(.trailing, Measure.content)
        .accessibilityHidden(true).allowsHitTesting(false)
        .task(id: image) {
          photo = nil
          guard let image, let cover = try? await PhotoRequest.load(image, preview: true),
            !Task.isCancelled else { return }
          photo = cover
        }
      }
    }
    .padding(Measure.gutter)
    .background {
      RoundedRectangle(cornerRadius: Measure.cardRadius, style: .continuous)
        .fill(LinearGradient(colors: [Ink.surface, Ink.Figure.blue.opacity(0.23)],
          startPoint: .bottomLeading, endPoint: .topTrailing))
    }
    .multilineTextAlignment(.leading).contentShape(Rectangle())
  }
}

struct LibraryCard: View {
  let title: String
  let symbol: String
  let colour: Color
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    let layout = size.isAccessibilitySize
      ? AnyLayout(HStackLayout(spacing: Measure.gap))
      : AnyLayout(VStackLayout(alignment: .leading, spacing: Measure.content))
    layout {
      Image(systemName: symbol + ".fill").symbolRenderingMode(.hierarchical)
        .font(.title2).foregroundStyle(colour).accessibilityHidden(true)
      Text(verbatim: title).font(TypeStyle.filter).fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
    .padding(Measure.inset)
    .background(Ink.libraryTile, in: .rect(cornerRadius: Measure.cardRadius, style: .continuous))
    .contentShape(Rectangle())
  }
}

extension Ink { static let libraryTile = Color(white: 0.135) }

struct LibrarySpecimen: View {
  @Environment(\.dynamicTypeSize) private var size
  @State private var action = ""

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.content) {
      Text("Library").font(TypeStyle.title).accessibilityAddTraits(.isHeader)
      Button { action = "Discoveries" } label: {
        DiscoveryCover(count: 6, topics: ["The blue hour", "Cyanotypes"], image: nil)
      }
      let layout = size.isAccessibilitySize
        ? AnyLayout(VStackLayout(spacing: Measure.gap))
        : AnyLayout(HStackLayout(spacing: Measure.gap))
      layout {
        card("Mail", "tray", Ink.Figure.blue)
        card("Messages", "bubble.left.and.bubble.right", Ink.Figure.teal)
        card("Notebook", "book.closed", Ink.Figure.gold)
      }
      if !action.isEmpty { Text(action).font(TypeStyle.detail) }
    }.buttonStyle(.plain)
  }

  private func card(_ title: String, _ symbol: String, _ colour: Color) -> some View {
    Button { action = title } label: { LibraryCard(title: title, symbol: symbol, colour: colour) }
  }
}
