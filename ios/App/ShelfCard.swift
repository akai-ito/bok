import ParallaxLogic
import SwiftUI

/// The cover is shared with Saved. Private bookmarks never initiate media requests.
struct ShelfCard: View {
  enum Format { case lead, paired, brief, saved }

  let item: Item
  var format: Format = .saved
  @Environment(\.dynamicTypeSize) private var size
  private enum Cover: Equatable {
    case image(URL)
    case publisher(VenuePreview)
  }
  @State private var loaded: (cover: Cover, photo: UIImage)?
  private var photo: UIImage? { loaded?.photo }

  private var cover: Cover? {
    guard !locked, let details = item.meta?.discovery else { return nil }
    if let image = details.photos.first { return .image(image.url) }
    return item.publisherPreview.map(Cover.publisher)
  }

  private var locked: Bool { item.meta?.restricted == true }
  private var source: String { item.meta?.publisher ?? item.meta?.from ?? item.source }
  private var book: Bool {
    item.meta?.category == "book" || (item.kind == "saved" && item.meta?.link?.contains("/book") == true)
  }
  private var style: (symbol: String, tint: Color) {
    if locked { return ("lock", Ink.secondary) }
    switch item.meta?.category {
    case "book", "essay": return ("book.closed.fill", Ink.Figure.gold)
    case "restaurant": return ("fork.knife", Ink.Figure.rose)
    case "festival", "film": return ("film.stack.fill", Ink.Data.strength)
    case "company", "technology": return ("building.2.fill", Ink.Figure.blue)
    case "travel", "venue": return ("map.fill", Ink.Figure.teal)
    case "event", "workshop": return ("calendar", Ink.Figure.gold)
    case "activity": return ("figure.walk", Ink.Data.walking)
    default: return (item.kind == "saved" ? "bookmark.fill" : "sparkles", Ink.Figure.teal)
    }
  }
  private var summary: String {
    if let latest = item.meta?.updates?.first {
      let title = LibraryMarkdown.preview(latest.title)
      return title == item.displayTitle ? LibraryMarkdown.preview(latest.body) : title
    }
    let hook = LibraryMarkdown.preview(item.meta?.hook ?? "")
    return hook.isEmpty || hook == item.displayTitle ? item.displayPreview : hook
  }

  var body: some View {
    let request = cover
    Group {
      switch format {
      case .lead, .paired: feature
      case .brief, .saved: compact
      }
    }
    .multilineTextAlignment(.leading)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(LinearGradient(colors: [style.tint.opacity(0.09), .clear],
      startPoint: .topLeading, endPoint: .bottomTrailing))
    .background(Ink.underlay)
    .clipShape(.rect(cornerRadius: Measure.cardRadius))
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .task(id: request) {
      guard loaded?.cover != request else { return }
      loaded = nil
      guard let request else { return }
      let url: URL
      switch request {
      case .image(let verified): url = verified
      case .publisher(let page):
        guard let preview = try? await PhotoRequest.preview(page), !Task.isCancelled else { return }
        url = preview.url
      }
      guard let image = try? await PhotoRequest.load(url, preview: true), !Task.isCancelled else { return }
      loaded = (request, image)
    }
  }

  private var feature: some View {
    let paired = format == .paired
    let inset = paired ? Measure.inset : Measure.content
    let showArt = !locked && (photo != nil || item.meta?.discovery?.photos.isEmpty == false)
    return VStack(alignment: .leading, spacing: 0) {
      if showArt {
        artwork.aspectRatio(paired ? (book ? 1 : 1.32) : (book ? 1.55 : 2.05), contentMode: .fit)
      }
      VStack(alignment: .leading, spacing: Measure.gap) {
        HStack(spacing: Measure.tight) {
          if !showArt { Image(systemName: style.symbol).accessibilityHidden(true) }
          Text(verbatim: kicker).lineLimit(size.isAccessibilitySize ? nil : 1)
          status
        }
        .font(TypeStyle.caption.weight(.medium)).foregroundStyle(style.tint)
        .padding(.trailing, showArt ? 0 : Measure.hit - inset)
        headline(font: paired ? .system(.headline, design: .serif) : TypeStyle.readingTitle)
        if paired { Spacer(minLength: 0) }
        HStack(spacing: Measure.gap) {
          if !locked && source != kicker {
            Text(verbatim: source).lineLimit(1)
          }
          Spacer(minLength: 0)
          date
        }.font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      }
      .padding(inset)
    }
    .frame(maxWidth: .infinity, maxHeight: paired ? .infinity : nil, alignment: .topLeading)
  }

  private var kicker: String {
    if locked { return "Saved" }
    if item.meta?.updates?.isEmpty == false { return "Updated" }
    return item.meta?.category?.capitalized ?? source
  }

  private var compact: some View {
    let large = size.isAccessibilitySize
    let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: Measure.gap))
      : AnyLayout(HStackLayout(alignment: .center, spacing: Measure.inset))
    return layout {
      artwork.frame(width: large ? 54 : book ? 68 : 84, height: large ? 54 : book ? 100 : 84)
        .clipShape(.rect(cornerRadius: Measure.artRadius))
      VStack(alignment: .leading, spacing: Measure.tight) {
        HStack(spacing: Measure.tight) {
          status
          Text(verbatim: format == .brief ? kicker : locked ? "Saved" : source).lineLimit(1)
          Spacer(minLength: 0)
          date
        }.font(TypeStyle.caption).foregroundStyle(style.tint)
          .padding(.trailing, format == .brief && !large ? Measure.hit - Measure.inset : 0)
        headline(font: .system(.headline, design: .serif))
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.padding(Measure.inset)
  }

  private var artwork: some View {
    Rectangle().fill(style.tint.opacity(0.10))
      .overlay {
        if !locked, let photo {
          let fit = book || item.meta?.category == "company" || photo.size.height > photo.size.width
          Image(uiImage: photo).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
        } else {
          Image(systemName: style.symbol).font(.title2).foregroundStyle(style.tint)
        }
      }.clipped().allowsHitTesting(false).accessibilityHidden(true)
  }

  @ViewBuilder private var status: some View {
    if !locked {
      if item.meta?.state == "saved" {
        Image(systemName: "bookmark.fill").accessibilityLabel("Saved")
      }
      if item.meta?.reading == "later" {
        Image(systemName: "clock").accessibilityLabel("Read later")
      } else if item.meta?.reading == "read" {
        Image(systemName: "checkmark.circle").accessibilityLabel("Read")
      }
    }
  }

  @ViewBuilder private var date: some View {
    if let date = LibraryGroup.date(item.date) {
      Text(date, format: .dateTime.day().month(.abbreviated)).foregroundStyle(Ink.secondary)
        .layoutPriority(1)
    }
  }

  @ViewBuilder private func headline(font: Font) -> some View {
    Text(verbatim: locked ? "Private bookmark" : item.displayTitle)
      .font(font).foregroundStyle(Ink.primary)
      .lineLimit(size.isAccessibilitySize ? nil : format == .paired ? 4 : format == .lead ? 3 : 2)
    if !locked {
      let text = summary
      if !text.isEmpty && text != item.displayTitle {
        Text(verbatim: text).font(format == .paired ? TypeStyle.caption : TypeStyle.detail)
          .foregroundStyle(Ink.passage)
          .lineLimit(size.isAccessibilitySize ? nil : format == .paired || format == .lead ? 3 : 2)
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
