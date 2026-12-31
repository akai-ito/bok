import ParallaxLogic
import SwiftUI

/// The feed borrows facts and artwork from each reader. No second article copy.
struct MagazineStory: View {
  enum Format { case cover, pair, portrait, collection, editorial, brief }
  let item: Item
  let format: Format
  @Environment(\.dynamicTypeSize) private var size

  private var details: DiscoveryDetails? {
    guard item.meta?.restricted != true, item.meta?.blocked != true else { return nil }
    return item.meta?.discovery
  }
  private var title: String { item.displayTitle }
  private var kind: String { item.meta?.category ?? "" }
  private var portrait: Bool { kind == "book" || kind == "film" }
  private var branch: RestaurantDetails.Branch? { details?.restaurant?.branch(nil) }
  private var pictureList: [AnswerMedia] {
    guard let d = details else { return [] }
    var images = d.images
    if let festival = d.festival {
      let picks = festival.programme?.picks.compactMap(\.art) ?? []
      if picks.count > 1 { images = picks }
    } else if let trip = d.travel?.experiences.first {
      images += trip.gallery
    } else if let branch {
      images = branch.photos + images
    } else if let company = d.company {
      let products = company.products.flatMap(\.pictures)
      if !products.isEmpty { images = products + images }
    } else if let tech = d.technology {
      images += tech.examples.flatMap(\.pictures)
    }
    return DiscoveryDetails.photos(images)
  }

  static func layout(_ item: Item, cover: Bool) -> Format {
    guard let d = item.meta?.discovery, item.meta?.restricted != true, item.meta?.blocked != true
    else { return .brief }
    if d.book != nil || d.film != nil { return .portrait }
    if d.essay != nil { return .editorial }
    if cover { return .cover }
    if d.travel != nil || d.restaurant != nil || d.activity != nil ||
      (d.festival?.programme?.picks.compactMap(\.art).count ?? 0) >= 2 ||
      d.technology?.examples.contains(where: { !$0.pictures.isEmpty }) == true ||
      d.company?.products.filter({ !$0.pictures.isEmpty }).count ?? 0 >= 2 {
      return .collection
    }
    return .brief
  }

  private var subhead: String {
    guard let d = details else { return "" }
    if let update = item.meta?.updates?.first {
      return LibraryMarkdown.preview(update.title == title ? update.body : update.title)
    }
    if let book = d.book { return book.authors.joined(separator: ", ") }
    if let film = d.film { return join([film.year, film.genre, film.duration]) }
    if let place = d.restaurant { return join([place.cuisine, branch?.area]) }
    if let essay = d.essay { return join([essay.byline, essay.label]) }
    if let guide = d.guide { return guide.label }
    if let festival = d.festival, let programme = festival.programme,
      programme.picks.contains(where: { $0.art != nil }) {
      return join([festival.place, String(programme.year) + " · " + programme.label])
    }
    if let company = d.company, let product = company.products.first(where: { !$0.pictures.isEmpty }) {
      return join([company.label, product.title])
    }
    if let tech = d.technology { return tech.label }
    if let trip = d.travel?.experiences.first { return join([d.travel?.region, trip.title]) }
    return LibraryMarkdown.preview(item.meta?.hook ?? item.displayPreview)
  }

  private var detail: String? {
    if let book = details?.book { return book.subtitle }
    if let dish = branch?.dishes.first(where: { $0.price != nil }) { return join([dish.name, dish.price]) }
    if let festival = details?.festival, format == .collection, let programme = festival.programme {
      return programme.picks.filter { $0.art != nil }.prefix(3).map(\.title).joined(separator: "  ·  ")
    }
    return nil
  }

  private func join(_ values: [String?]) -> String {
    values.compactMap { $0 }.filter { !$0.isEmpty && $0 != title }.joined(separator: " · ")
  }

  var body: some View {
    let photos = pictureList
    let preview = details == nil ? nil : item.publisherPreview
    let horizontal = format == .brief || format == .portrait
    let beside = horizontal && !size.isAccessibilitySize
    let layout = beside ? AnyLayout(HStackLayout(alignment: .center, spacing: Measure.content))
      : AnyLayout(VStackLayout(alignment: .leading, spacing: Measure.inset))
    layout {
      if (!photos.isEmpty || preview != nil) && format != .editorial {
        let art = MagazineArt(pictures: photos, format: format, subject: title,
          preview: preview, protect: portrait || (kind == "company" && format == .brief),
          route: details?.travel?.experiences.first?.track?.path ?? [])
          .id(photos.map(\.url))
        if beside {
          art.frame(width: portrait ? 112 : 88, height: portrait ? 170 : 96)
        } else {
          art.aspectRatio(ratio, contentMode: .fit)
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        if format != .pair {
          HStack(spacing: Measure.gap) {
            if item.meta?.updates?.isEmpty == false { Text("Updated").foregroundStyle(Ink.accent) }
            else { Text(verbatim: label) }
            if item.meta?.loved == true { Image(systemName: "heart.fill").accessibilityLabel("Loved") }
            if item.meta?.state == "saved" { Image(systemName: "bookmark.fill").accessibilityLabel("Saved") }
            if item.meta?.reading == "later" { Image(systemName: "clock").accessibilityLabel("Read later") }
            if item.meta?.reading == "read" { Image(systemName: "checkmark.circle").accessibilityLabel("Read") }
          }
          .font(TypeStyle.caption.weight(.medium)).foregroundStyle(Ink.accent)
        }
        Text(verbatim: title).font(titleFont).foregroundStyle(Ink.primary)
          .fixedSize(horizontal: false, vertical: true)
        if !subhead.isEmpty && subhead != title {
          Text(verbatim: subhead).font(format == .pair ? TypeStyle.caption : TypeStyle.detail)
            .foregroundStyle(Ink.passage).lineLimit(size.isAccessibilitySize ? nil : 3)
            .fixedSize(horizontal: false, vertical: true)
        }
        if let detail, !detail.isEmpty {
          Text(verbatim: detail).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            .lineLimit(size.isAccessibilitySize ? nil : 2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.trailing, beside || format == .editorial || photos.isEmpty ? Measure.hit : 0)
      .padding(.vertical, format == .editorial ? 14 : 2)
    }
    .multilineTextAlignment(.leading)
    .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private var ratio: Double {
    switch format {
    case .cover: 1.04
    case .collection: 1.54
    case .pair: 1.04
    case .portrait: 1.38
    default: 1.8
    }
  }

  private var label: String {
    switch kind {
    case "restaurant": "Food & drink"
    case "essay": "Essay"
    default: kind.capitalized
    }
  }

  private var titleFont: Font {
    switch format {
    case .cover: .system(.largeTitle, design: .serif, weight: .medium)
    case .editorial: .system(.title, design: .serif, weight: .regular)
    case .brief, .pair: TypeStyle.readingRow
    case .portrait, .collection: .system(.title2, design: .serif, weight: .medium)
    }
  }
}
