import ParallaxLogic
import SwiftUI

struct BookReading: View {
  let item: Item
  let details: DiscoveryDetails
  let book: DiscoveryDetails.Book
  let ask: (String) -> Void

  private enum Panel: String, Identifiable {
    case edition = "This edition", related = "Related books", sources = "Sources"
    case why = "Why this?", ask = "Ask Bok"
    var id: String { rawValue }
  }

  @Environment(\.dynamicTypeSize) private var size
  @State private var panel: Panel?
  @State private var question: String?
  private var edition: DiscoveryDetails.Book.Edition { book.edition }
  private var editionLabel: String {
    [edition.imprint, edition.format].compactMap { $0 }.joined(separator: " · ")
  }
  private var facts: String {
    [edition.date, edition.pages.map { "\($0) pages" }, edition.price]
      .compactMap { $0 }.joined(separator: " · ")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gutter) {
      let layout = size.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: Measure.content))
        : AnyLayout(HStackLayout(alignment: .center, spacing: Measure.content))
      layout {
        if let cover = details.photos.first {
          BookArt(art: cover, credit: details.images.first?.source, ratio: 0.66)
            .frame(width: size.isAccessibilitySize ? 140 : 112)
        }
        VStack(alignment: .leading, spacing: Measure.gap) {
          Text(verbatim: item.title)
            .font(.system(.title, design: .serif, weight: .medium))
            .tracking(-0.4).accessibilityAddTraits(.isHeader)
          Text(book.authors.formatted(.list(type: .and))).font(.body.weight(.medium))
          if let subtitle = book.subtitle {
            Text(subtitle).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          }
          if let name = book.illustrator { credit("Illustrated by " + name) }
          if let name = book.translator { credit("Translated by " + name) }
        }.fixedSize(horizontal: false, vertical: true)
      }
      let paragraphs = item.body.components(separatedBy: "\n\n")
      ForEach(paragraphs.indices, id: \.self) { index in
        Text(verbatim: paragraphs[index]).font(.system(.body, design: .serif))
          .foregroundStyle(Ink.passage).lineSpacing(4).textSelection(.enabled)
        if index == 0, let art = details.photos.dropFirst().first {
          VStack(alignment: .leading, spacing: Measure.gap) {
            BookArt(art: art, credit: details.images.last?.source, ratio: 1.55)
            credit(art.caption)
          }
        }
      }
      VStack(alignment: .leading, spacing: Measure.inset) {
        Divider()
        Button { panel = .edition } label: {
          HStack {
            VStack(alignment: .leading, spacing: Measure.tight) {
              Text(editionLabel).font(TypeStyle.cardTitle)
              if !facts.isEmpty { credit(facts) }
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Ink.secondary)
          }.frame(minHeight: Measure.hit).contentShape(Rectangle())
        }.buttonStyle(.plain).multilineTextAlignment(.leading)
          .accessibilityIdentifier("Book edition")
        Divider()
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Measure.content) { tools }.fixedSize(horizontal: true, vertical: false)
          VStack(alignment: .leading, spacing: 0) { tools }
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
    .sheet(item: $panel, onDismiss: {
      if let question { self.question = nil; ask(question) }
    }) { page in
      NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: Measure.content) {
            content(page)
          }.frame(maxWidth: .infinity, alignment: .leading).padding(Measure.gutter)
        }
        .navigationTitle(page.rawValue).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done", systemImage: "checkmark") { panel = nil }
          }
        }
      }.presentationDetents(size.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible).tint(Ink.Data.water)
    }
  }

  private func credit(_ text: String) -> some View {
    Text(verbatim: text).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
  }

  @ViewBuilder private var tools: some View {
    if book.startingPoint != nil || book.related?.isEmpty == false { tool(.related) }
    tool(.sources)
    if item.meta?.why?.isEmpty == false || !details.origins.isEmpty { tool(.why) }
    tool(.ask)
  }

  private func tool(_ page: Panel) -> some View {
    Button { panel = page } label: {
      Text(page.rawValue).font(.subheadline.weight(.medium)).frame(minHeight: Measure.hit)
        .foregroundStyle(page == .ask ? Ink.Data.water : Ink.secondary)
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
  }

  @ViewBuilder private func content(_ page: Panel) -> some View {
    switch page {
    case .edition:
      Text(editionLabel).font(TypeStyle.headline)
      if !facts.isEmpty { Text(facts) }
      if let isbn = edition.isbn { credit("ISBN " + isbn).textSelection(.enabled) }
      Divider()
      if let sample = book.sample { link("Read a sample", sample) }
      if let buy = book.buy { link("Where to buy", buy) }
      if ![book.buy, book.sample].contains(edition.url) {
        link("View at " + edition.imprint, edition.url)
      }
    case .related:
      if let start = book.startingPoint {
        VStack(alignment: .leading, spacing: Measure.gap) {
          Text("Where to start").font(TypeStyle.headline).accessibilityAddTraits(.isHeader)
          Text(verbatim: start).lineSpacing(3).foregroundStyle(Ink.passage)
        }
      }
      ForEach(book.related ?? [], id: \.url) { other in
        if let url = URL(string: other.url), AnswerMedia.canEmbed(url) {
          Divider()
          VStack(alignment: .leading, spacing: Measure.gap) {
            Text(verbatim: other.role).font(TypeStyle.filter).foregroundStyle(Ink.Data.water)
            Link(destination: url) {
              HStack {
                VStack(alignment: .leading, spacing: Measure.tight) {
                  Text(verbatim: other.title).font(TypeStyle.readingRow)
                  credit(other.authors.formatted(.list(type: .and)))
                }
                Spacer()
                Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(Ink.secondary)
              }.frame(minHeight: Measure.hit).contentShape(Rectangle())
            }.buttonStyle(.plain).multilineTextAlignment(.leading)
              .accessibilityHint(url.host ?? "").accessibilityIdentifier("Related book source")
            Text(verbatim: other.connection).foregroundStyle(Ink.passage).lineSpacing(3)
          }
        }
      }
    case .sources:
      if let checked = book.checked, let date = LibraryGroup.date(checked) {
        credit("Checked " + date.formatted(date: .long, time: .omitted))
      }
      if let gaps = book.gaps, !gaps.isEmpty {
        DisclosureGroup("What Bok couldn’t verify") {
          VStack(alignment: .leading, spacing: Measure.inset) {
            ForEach(gaps, id: \.self) { gap in credit(gap) }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, Measure.inset)
        }.frame(minHeight: Measure.hit)
      }
      link(edition.imprint, edition.url)
      ForEach(details.references.indices, id: \.self) { i in
        let ref = details.references[i]
        link(ref.title, ref.url)
      }
    case .why:
      if let why = item.meta?.why, !why.isEmpty { LibraryReading(why) }
      ForEach(details.origins, id: \.self) { id in DiscoveryOrigin(id: id) }
    case .ask:
      ForEach(details.prompts, id: \.self) { prompt in
        Button { question = prompt; panel = nil } label: {
          HStack {
            Text(verbatim: prompt).multilineTextAlignment(.leading)
            Spacer()
            Image(systemName: "arrow.up.left")
          }.frame(minHeight: Measure.hit).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint("Opens an editable question with the book attached")
      }
      Button("Ask your own question", systemImage: "bubble.left") {
        question = ""; panel = nil
      }.frame(minHeight: Measure.hit)
    }
  }

  @ViewBuilder private func link(_ label: String, _ raw: String) -> some View {
    if let url = URL(string: raw), AnswerMedia.canEmbed(url) {
      Link(destination: url) {
        HStack {
          Text(verbatim: label).multilineTextAlignment(.leading)
          Spacer()
          Image(systemName: "arrow.up.right").font(.footnote)
        }.frame(minHeight: Measure.hit).contentShape(Rectangle())
      }.accessibilityHint(url.host ?? "")
    }
  }
}

private struct BookArt: View {
  let art: AnswerMedia
  let credit: String?
  let ratio: CGFloat
  private struct Selection: Identifiable {
    let image: UIImage
    let id: URL
  }
  @State private var selected: Selection?

  var body: some View {
    Color.clear.aspectRatio(ratio, contentMode: .fit).overlay {
      WebPhoto(item: art, compact: true, open: { image in
        selected = Selection(image: image, id: art.url)
      }, uncropped: true)
    }
    .fullScreenCover(item: $selected) { selection in
      BookViewer(image: selection.image, caption: art.caption, credit: credit)
    }
  }
}

private struct BookViewer: View {
  let image: UIImage
  let caption: String
  let credit: String?
  @Environment(\.dismiss) private var dismiss
  @State private var zoom: CGFloat = 1
  @GestureState private var pinch: CGFloat = 1

  var body: some View {
    NavigationStack {
      VStack(spacing: Measure.inset) {
        GeometryReader { frame in
          let scale = min(5, max(1, zoom * pinch))
          let fit = min(frame.size.width / image.size.width, frame.size.height / image.size.height)
          ScrollView([.horizontal, .vertical]) {
            Image(uiImage: image).resizable()
              .frame(width: image.size.width * fit * scale, height: image.size.height * fit * scale)
              .accessibilityLabel(caption).accessibilityIdentifier("Full photo")
          }.defaultScrollAnchor(.center).scrollIndicators(.hidden)
            .simultaneousGesture(MagnifyGesture()
              .updating($pinch) { value, state, _ in state = value.magnification }
              .onEnded { zoom = min(5, max(1, zoom * $0.magnification)) })
            .onTapGesture(count: 2) { zoom = zoom > 1 ? 1 : 2 }
        }
        if let credit, let url = URL(string: credit), AnswerMedia.canEmbed(url) {
          Link(caption, destination: url).font(TypeStyle.detail).padding(.horizontal)
            .multilineTextAlignment(.center).frame(minHeight: Measure.hit)
        }
      }.toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close viewer", systemImage: "xmark") { dismiss() }
        }
        ToolbarItem(placement: .primaryAction) {
          Button(zoom > 1 ? "Fit image" : "Zoom in",
            systemImage: zoom > 1 ? "minus.magnifyingglass" : "plus.magnifyingglass") {
            zoom = zoom > 1 ? 1 : 2
          }
        }
      }
    }
  }
}
