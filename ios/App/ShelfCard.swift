import ParallaxLogic
import SwiftUI

/// The same compact cover follows an article into Saved. Private bookmarks never load media.
struct ShelfCard: View {
  let item: Item
  var actions = false
  @Environment(\.dynamicTypeSize) private var size
  @State private var photo: UIImage?
  private var locked: Bool { item.meta?.restricted == true }
  private var source: String { item.meta?.publisher ?? item.meta?.from ?? item.source }
  private var style: (String, Color) {
    if locked { return ("lock", Ink.secondary) }
    switch item.meta?.category {
    case "book", "essay": return ("book.closed.fill", Ink.Figure.gold)
    case "restaurant": return ("fork.knife", Ink.Figure.rose)
    case "festival", "film": return ("film.stack.fill", Ink.Data.strength)
    case "company", "technology": return ("building.2.fill", Ink.Figure.blue)
    case "travel", "venue": return ("map.fill", Ink.Figure.teal)
    default: return (item.kind == "saved" ? "bookmark.fill" : "sparkles", Ink.Figure.teal)
    }
  }

  var body: some View {
    let book = item.meta?.category == "book"
      || (item.kind == "saved" && item.meta?.link?.contains("/book") == true)
    let large = size.isAccessibilitySize
    let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: Measure.gap))
      : AnyLayout(HStackLayout(alignment: .center, spacing: Measure.inset))
    layout {
      ZStack {
        if let photo {
          Image(uiImage: photo).resizable()
            .aspectRatio(contentMode: book || item.meta?.category == "company" || photo.size.height > photo.size.width ? .fit : .fill)
        } else {
          Image(systemName: style.0).font(.title2).foregroundStyle(style.1)
        }
      }
      .frame(width: large ? 54 : book ? 68 : 84, height: large ? 54 : book ? 100 : 84)
      .background(style.1.opacity(0.12)).clipShape(.rect(cornerRadius: Measure.inset))
      .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Measure.tight) {
        HStack(spacing: Measure.tight) {
          if item.meta?.state == "saved" { Image(systemName: "bookmark.fill").accessibilityLabel("Saved") }
          Text(verbatim: locked ? "Saved" : source).lineLimit(1)
          Spacer(minLength: 0)
          if let date = LibraryGroup.date(item.date) {
            Text(date, format: .dateTime.day().month(.abbreviated)).foregroundStyle(Ink.secondary)
          }
        }.font(TypeStyle.caption).foregroundStyle(style.1)
          .padding(.trailing, actions && !large ? 25 : 0)
        Text(verbatim: locked ? "Private bookmark" : item.displayTitle)
          .font(.system(.headline, design: .serif)).foregroundStyle(Ink.primary)
          .lineLimit(large ? nil : 2)
        if !locked {
          let summary = item.meta?.hook.map { LibraryMarkdown.preview($0) } ?? item.displayPreview
          if !summary.isEmpty && summary != item.displayTitle {
            Text(verbatim: summary).font(TypeStyle.detail).foregroundStyle(Ink.passage).lineLimit(2)
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.multilineTextAlignment(.leading).padding(Measure.inset)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(LinearGradient(colors: [style.1.opacity(0.055), .clear],
        startPoint: .topLeading, endPoint: .bottomTrailing))
      .background(Ink.underlay).clipShape(.rect(cornerRadius: Measure.cardRadius))
      .contentShape(Rectangle())
      .task(id: item.id) {
        guard !locked, photo == nil, let details = item.meta?.discovery else { return }
        if let url = details.photos.first?.url {
          photo = try? await PhotoRequest.load(url, preview: true)
        } else if let request = item.publisherPreview,
          let image = try? await PhotoRequest.preview(request), !Task.isCancelled {
          photo = try? await PhotoRequest.load(image.url, preview: true)
        }
      }
  }
}

extension Item {
  var publisherPreview: VenuePreview? {
    guard let link = meta?.link, let page = URL(string: link), meta?.restricted != true else { return nil }
    return VenuePreview(topic: meta?.topic ?? displayTitle, publisher: page)
  }
}
