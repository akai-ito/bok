import ParallaxLogic
import SwiftUI

struct FestivalReading: View {
  typealias Pick = FestivalDetails.Pick
  let item: Item
  let details: DiscoveryDetails
  let festival: FestivalDetails
  let ask: (String) -> Void
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var pick: Pick?
  @State private var page: Panel?
  @State private var image: URL?

  private enum Panel: String, Identifiable {
    case visit = "Plan a visit", entries = "Call for entries"
    var id: String { rawValue }
  }

  private var festivalArt: [AnswerMedia] {
    let pictures = festival.programme?.picks.compactMap { $0.photo?.url } ?? []
    return details.photos.filter { !pictures.contains($0.url) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gutter) {
      VStack(alignment: .leading, spacing: Measure.gap) {
        Text(verbatim: item.title).font(TypeStyle.readingTitle).tracking(-0.4)
          .accessibilityAddTraits(.isHeader).accessibilityIdentifier("Festival title")
        if let event = festival.edition {
          Text(verbatim: event.dates).font(TypeStyle.label).foregroundStyle(Ink.Data.walking)
        }
        if !festival.place.isEmpty {
          Text(verbatim: festival.place).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
      }
      if festival.programme?.picks.isEmpty != false { artwork }
      ReaderPassage(text: item.body)
      if let programme = festival.programme {
        VStack(alignment: .leading, spacing: Measure.inset) {
          if let url = URL(string: programme.url), AnswerMedia.canEmbed(url) {
            Link(destination: url) {
              HStack(spacing: Measure.gap) {
                Text(String(programme.year)).foregroundStyle(Ink.Figure.gold)
                Text(verbatim: programme.label).foregroundStyle(Ink.primary)
                Spacer(minLength: Measure.tight)
                Image(systemName: "arrow.up.right").font(.footnote)
              }.font(TypeStyle.headline).frame(minHeight: Measure.hit).contentShape(Rectangle())
            }.multilineTextAlignment(.leading).accessibilityAddTraits(.isHeader)
              .accessibilityIdentifier("Programme source")
          }
          selections(programme.picks)
        }
      }
      VStack(spacing: 0) {
        Divider()
        if let event = festival.edition {
          ReaderRow(title: Panel.visit.rawValue, icon: "mappin.and.ellipse", detail: event.venue) {
            page = .visit
          }
          Divider()
        }
        if festival.entries != nil {
          ReaderRow(title: Panel.entries.rawValue, icon: "doc.text") { page = .entries }
          Divider()
        }
      }
      DiscoveryNotes(item: item, details: details, checked: festival.checked, gaps: festival.gaps, ask: ask)
    }.frame(maxWidth: .infinity, alignment: .leading).tint(Ink.Data.water)
    .sheet(item: $pick) { choice in
      if let programme = festival.programme {
        ReaderSheet(title: String(programme.year) + " · " + programme.label, large: choice.photo != nil || choice.trailer != nil) {
          ProgrammeDetail(choice: choice)
        }
      }
    }
    .sheet(item: $page) { panel in
      ReaderSheet(title: panel.rawValue, large: panel == .entries) { sheet(panel) }
    }
  }

  @ViewBuilder private var artwork: some View {
    if !festivalArt.isEmpty {
      DiscoveryGallery(photos: festivalArt, credits: details.images, source: item.meta?.link,
        current: $image, identifier: "Festival artwork")
    }
  }

  @ViewBuilder private func selections(_ picks: [Pick]) -> some View {
    if picks.count > 1 && picks.allSatisfy({ $0.photo != nil }) && !size.isAccessibilitySize {
      let sideScale: CGFloat = reduce ? 1 : 0.95
      let posters = picks.allSatisfy { ($0.aspect ?? 1) < 0.95 }
      ScrollView(.horizontal) {
        HStack(alignment: .top, spacing: Measure.content) {
          ForEach(picks) { choice in
            Button { pick = choice } label: {
              VStack(alignment: .leading, spacing: Measure.gap) {
                ProgrammeImage(choice: choice)
                  .aspectRatio(posters ? 0.73 : 1.66, contentMode: .fit)
                title(choice)
              }.contentShape(Rectangle())
            }.buttonStyle(.plain).multilineTextAlignment(.leading)
              .accessibilityIdentifier("Programme pick")
              .containerRelativeFrame(.horizontal) { width, _ in width * (posters ? 0.46 : 0.77) }
              .scrollTransition(.interactive, axis: .horizontal) { card, phase in
                card.scaleEffect(phase.isIdentity ? 1 : sideScale)
                  .opacity(phase.isIdentity ? 1 : 0.65)
              }
          }
        }.scrollTargetLayout()
      }.scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
        .contentMargins(.horizontal, Measure.gutter, for: .scrollContent)
        .padding(.horizontal, -Measure.gutter).scrollIndicators(.hidden)
        .accessibilityIdentifier("Festival programme")
    } else {
      ForEach(picks) { choice in
        Button { pick = choice } label: {
          HStack(spacing: Measure.inset) {
            if choice.photo != nil && !size.isAccessibilitySize {
              ProgrammeImage(choice: choice).frame(width: 84, height: 70)
            }
            title(choice)
          }.frame(minHeight: Measure.hit).contentShape(Rectangle())
        }.buttonStyle(.plain).multilineTextAlignment(.leading)
          .accessibilityIdentifier("Programme pick")
        if choice.id != picks.last?.id { Divider() }
      }
    }
  }

  private func title(_ choice: Pick) -> some View {
    HStack(spacing: Measure.inset) {
      VStack(alignment: .leading, spacing: Measure.tight) {
        Text(verbatim: choice.title).font(TypeStyle.readingRow)
        let subtitle = [choice.credit, choice.duration].filter { !$0.isEmpty }.joined(separator: " · ")
        if !subtitle.isEmpty {
          Text(verbatim: subtitle).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
        if !choice.screening.isEmpty {
          Text(verbatim: choice.screening).font(TypeStyle.detail).foregroundStyle(Ink.Data.walking)
        }
      }.fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Ink.secondary)
    }
  }

  @ViewBuilder private func sheet(_ panel: Panel) -> some View {
    switch panel {
    case .visit:
      if let event = festival.edition {
        if festival.programme?.picks.isEmpty == false { artwork }
        Text(verbatim: event.dates).font(TypeStyle.readingRow)
        Text([event.venue, festival.place].filter { !$0.isEmpty }.joined(separator: " · "))
          .font(TypeStyle.label)
        ReaderPassage(text: event.visit)
        ReaderLink(title: "Audience tickets", raw: event.ticketLink(on: Date()))
        ReaderLink(title: "Event details", raw: event.url)
        if item.meta?.link != event.url {
          ReaderLink(title: "Festival website", raw: item.meta?.link)
        }
      }
    case .entries:
      if let entries = festival.entries {
        Text(verbatim: item.title + " · " + String(entries.year)).font(TypeStyle.readingRow)
        ReaderPassage(text: entries.eligibility)
        ForEach(entries.deadlines.indices, id: \.self) { i in
          let deadline = entries.deadlines[i]
          Divider()
          VStack(alignment: .leading, spacing: Measure.tight) {
            Text(verbatim: deadline.label).font(TypeStyle.filter).foregroundStyle(Ink.secondary)
            Text(verbatim: FestivalDetails.day(deadline.date) ?? deadline.date).font(TypeStyle.headline)
            if !deadline.fee.isEmpty {
              Text(verbatim: deadline.fee).font(TypeStyle.detail).foregroundStyle(Ink.passage)
            }
          }
        }
        Divider()
        ReaderPassage(text: entries.note)
        ReaderLink(title: "Entry rules and fees", raw: entries.url)
      }
    }
  }
}

private struct ProgrammeImage: View {
  let choice: FestivalDetails.Pick
  @State private var image: UIImage?
  @State private var failed = false
  var body: some View {
    Ink.underlay.overlay {
      if let image {
        Image(uiImage: image).resizable()
          .aspectRatio(contentMode: image.size.width < image.size.height ? .fit : .fill)
      } else if failed {
        Image(systemName: "photo").foregroundStyle(Ink.secondary)
      } else {
        LoadingMark()
      }
    }.clipShape(.rect(cornerRadius: Measure.artRadius)).accessibilityHidden(true)
      .task(id: choice.photo?.url) {
        guard let url = choice.photo?.url else { return }
        do { image = try await PhotoRequest.discoveryPhoto(url, pixels: 720) }
        catch { if !Task.isCancelled { failed = true } }
      }
  }
}

private struct ProgrammeDetail: View {
  let choice: FestivalDetails.Pick
  var body: some View {
    TrailerArtwork(title: choice.title, images: choice.art.map { [$0] } ?? [],
      trailer: choice.trailer, source: choice.url).id(choice.id)
    VStack(alignment: .leading, spacing: Measure.gap) {
      Text(verbatim: choice.title).font(TypeStyle.readingTitle).accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("Programme title")
      let subtitle = [choice.credit, choice.duration].filter { !$0.isEmpty }.joined(separator: " · ")
      if !subtitle.isEmpty { Text(verbatim: subtitle).foregroundStyle(Ink.secondary) }
      if !choice.screening.isEmpty {
        Text(verbatim: choice.screening).font(TypeStyle.label).foregroundStyle(Ink.Data.walking)
      }
    }
    ReaderPassage(text: choice.about)
    if choice.detailUrl != choice.trailer || choice.trailer == nil {
      ReaderLink(title: choice.sharedPage == true || choice.detailUrl == nil
        ? "Festival programme and coverage" : "More about this selection",
        raw: choice.detailUrl ?? choice.url)
    }
  }
}
