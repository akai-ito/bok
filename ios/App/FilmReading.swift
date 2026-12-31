import ParallaxLogic
import SwiftUI

struct FilmReading: View {
  let item: Item
  let details: DiscoveryDetails
  let film: FilmDetails
  let ask: (String) -> Void
  @State private var page: Panel?
  @State private var photo: URL?

  private enum Panel: String, Identifiable {
    case watch = "Where to watch", order = "Viewing order", related = "More like this"
    var id: String { rawValue }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.content) {
      if !details.photos.isEmpty {
        DiscoveryGallery(photos: details.photos, credits: details.images,
          source: item.meta?.link, current: $photo, identifier: "Film artwork")
      }
      VStack(alignment: .leading, spacing: Measure.gap) {
        Text(verbatim: item.title).font(.system(.largeTitle, design: .serif, weight: .medium))
          .tracking(-0.5).accessibilityAddTraits(.isHeader).accessibilityIdentifier("Film title")
        Text([film.year, film.format, film.genre, film.certificate].filter { !$0.isEmpty }
          .joined(separator: "  ·  ")).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        if !film.duration.isEmpty {
          Text(verbatim: film.duration).font(TypeStyle.filter).foregroundStyle(Ink.Data.walking)
        }
        if let trailer = film.trailer, let url = URL(string: trailer), AnswerMedia.canEmbed(url) {
          Link(destination: url) {
            Label("Watch trailer", systemImage: "play.fill").font(TypeStyle.filter)
              .frame(minHeight: Measure.hit)
          }.accessibilityHint(url.host ?? "")
        }
      }
      ReaderPassage(text: item.body)
      VStack(alignment: .leading, spacing: Measure.gap) {
        if !film.credits.isEmpty { Text(verbatim: film.credits).font(TypeStyle.cardTitle) }
        if !film.cast.isEmpty {
          Text(film.cast.formatted(.list(type: .and))).font(TypeStyle.detail)
            .foregroundStyle(Ink.secondary).lineSpacing(2)
        }
        ForEach(film.ratings, id: \.title) { rating in
          if let url = URL(string: rating.url), AnswerMedia.canEmbed(url) {
            Link(destination: url) {
              HStack(spacing: Measure.gap) {
                Text(verbatim: rating.score).font(TypeStyle.headline).foregroundStyle(Ink.Figure.gold)
                Text(verbatim: rating.title).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
                Image(systemName: "arrow.up.right").font(.caption)
              }.frame(minHeight: Measure.hit)
            }.multilineTextAlignment(.leading)
          }
        }
      }
      VStack(spacing: 0) {
        Divider()
        if !film.watch.isEmpty {
          ReaderRow(title: Panel.watch.rawValue, icon: "tv",
            detail: "UK · " + film.watch.map(\.title).joined(separator: ", ")) { page = .watch }
          Divider()
        }
        if !film.order.isEmpty {
          ReaderRow(title: film.kind == "series" ? "Seasons" : Panel.order.rawValue, icon: "list.number",
            detail: film.order.first?.title) { page = .order }
          Divider()
        }
        if !film.related.isEmpty || (!film.start.isEmpty && film.order.isEmpty) {
          ReaderRow(title: film.related.isEmpty ? "Where to start" : Panel.related.rawValue,
            icon: "film.stack") { page = .related }
          Divider()
        }
      }
      DiscoveryNotes(item: item, details: details, checked: film.checked, gaps: film.gaps, ask: ask)
    }.frame(maxWidth: .infinity, alignment: .leading).tint(Ink.Data.water)
      .sheet(item: $page) { panel in
        ReaderSheet(title: panel == .related && film.related.isEmpty ? "Where to start" : panel.rawValue,
          large: panel == .order && film.order.count > 4) { sheet(panel) }
      }
  }

  @ViewBuilder private func sheet(_ panel: Panel) -> some View {
    switch panel {
    case .watch:
      if let date = LibraryGroup.date(film.checked) {
        Text("United Kingdom · Checked " + date.formatted(date: .long, time: .omitted))
          .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
      ForEach(film.watch, id: \.title) { service in
        ReaderLink(title: service.title, raw: service.url, detail: service.offer)
      }
    case .order:
      ReaderPassage(text: film.start)
      ForEach(film.order.indices, id: \.self) { i in
        let part = film.order[i]
        Divider()
        HStack(alignment: .firstTextBaseline, spacing: Measure.content) {
          if film.kind == "collection" {
            Text(String(i + 1)).font(TypeStyle.readingRow.monospacedDigit())
              .foregroundStyle(Ink.secondary)
          }
          ReaderLink(title: part.title, raw: part.url,
            detail: [part.year, part.duration].filter { !$0.isEmpty }.joined(separator: " · "))
        }
      }
    case .related:
      if film.order.isEmpty { ReaderPassage(text: film.start) }
      ForEach(film.related, id: \.title) { entry in
        Divider()
        VStack(alignment: .leading, spacing: Measure.tight) {
          ReaderLink(title: entry.title, raw: entry.url)
          Text(verbatim: entry.connection).foregroundStyle(Ink.passage).lineSpacing(3)
        }
      }
    }
  }
}
