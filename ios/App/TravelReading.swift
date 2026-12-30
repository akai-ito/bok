import MapKit
import ParallaxLogic
import SwiftUI

struct TravelReading: View {
  typealias Outing = TravelDetails.Outing
  let item: Item
  let details: DiscoveryDetails
  let travel: TravelDetails
  let ask: (String) -> Void
  @Environment(\.dynamicTypeSize) private var size
  @State private var selection = ""
  @State private var panel: Panel?
  @State private var question: String?
  @State private var overview: URL?

  private enum Panel: String, Identifiable {
    case visit = "Plan your visit", season = "When to go", sources = "Sources"
    case why = "Why this?", ask = "Ask Bok"
    var id: String { rawValue }
  }

  var body: some View {
    if let trip = travel.experiences.first(where: { $0.id == selection }) ?? travel.experiences.first {
      VStack(alignment: .leading, spacing: Measure.content) {
        VStack(alignment: .leading, spacing: Measure.gap) {
          Text(verbatim: item.title).font(TypeStyle.readingTitle).tracking(-0.4)
            .accessibilityAddTraits(.isHeader)
          if !travel.region.isEmpty {
            Text(verbatim: travel.region).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          }
          if travel.experiences.count > 1 {
            if size.isAccessibilitySize {
              Menu {
                ForEach(travel.experiences) { option in
                  Button(option.label) { selection = option.id }
                }
              } label: {
                Label(trip.label, systemImage: "map").frame(minHeight: Measure.hit)
              }
            } else {
              ScopeStrip(values: travel.experiences.map { ($0.id, $0.label) },
                selection: Binding(get: { trip.id }, set: { selection = $0 }))
            }
          }
        }
        TravelJourney(trip: trip, region: travel.region).id(trip.id)
        VStack(alignment: .leading, spacing: Measure.gap) {
          Text(verbatim: trip.title).font(TypeStyle.readingRow).accessibilityAddTraits(.isHeader)
          if !trip.facts.isEmpty {
            Text(trip.facts.joined(separator: "  ·  ")).font(TypeStyle.detail)
              .foregroundStyle(Ink.Data.walking).lineSpacing(3)
          }
        }
        passage(trip.about)
        VStack(spacing: 0) {
          Divider()
          more(.visit, "signpost.right")
          Divider()
          if travel.season != nil {
            more(.season, "calendar")
            Divider()
          }
        }
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Measure.gutter) { tools }.fixedSize(horizontal: true, vertical: false)
          VStack(alignment: .leading, spacing: 0) { tools }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .tint(Ink.Data.water)
      .sheet(item: $panel, onDismiss: {
        if let question { self.question = nil; ask(question) }
      }) { page in
        NavigationStack {
          ScrollView {
            VStack(alignment: .leading, spacing: Measure.content) {
              sheet(page, trip)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(Measure.gutter)
          }
          .navigationTitle(page.rawValue).navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("Done", systemImage: "checkmark") { panel = nil }
            }
          }
        }
        .presentationDetents(size.isAccessibilitySize || page == .visit ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible).tint(Ink.Data.water)
      }
    }
  }

  private func passage(_ text: String) -> some View {
    Text(verbatim: text).font(.system(.body, design: .serif)).lineSpacing(4)
      .foregroundStyle(Ink.passage).textSelection(.enabled)
  }

  private func more(_ page: Panel, _ icon: String) -> some View {
    Button { panel = page } label: {
      HStack(spacing: Measure.inset) {
        Image(systemName: icon).foregroundStyle(Ink.Data.water).frame(width: 22)
        Text(page.rawValue).font(TypeStyle.body)
        Spacer()
        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Ink.secondary)
      }.frame(minHeight: 54).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }

  @ViewBuilder private var tools: some View {
    tool(.sources)
    if item.meta?.why?.isEmpty == false || !details.origins.isEmpty { tool(.why) }
    tool(.ask)
  }

  private func tool(_ page: Panel) -> some View {
    Button { panel = page } label: {
      Text(page.rawValue).font(TypeStyle.filter).frame(minHeight: Measure.hit)
        .foregroundStyle(page == .ask ? Ink.Data.water : Ink.secondary).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }

  @ViewBuilder private func link(_ label: String, _ raw: String?) -> some View {
    if let raw, let url = URL(string: raw), AnswerMedia.canEmbed(url) {
      Link(destination: url) {
        HStack {
          Text(verbatim: label).multilineTextAlignment(.leading)
          Spacer()
          Image(systemName: "arrow.up.right").font(.footnote)
        }.frame(minHeight: Measure.hit).contentShape(Rectangle())
      }.accessibilityHint(url.host ?? "")
    }
  }

  @ViewBuilder private func sheet(_ page: Panel, _ trip: Outing) -> some View {
    switch page {
    case .visit:
      Text(trip.title).font(TypeStyle.readingRow)
      link("Open guide", trip.url)
      ForEach(trip.visit.indices, id: \.self) { index in
        let note = trip.visit[index]
        VStack(alignment: .leading, spacing: Measure.tight) {
          Divider()
          link(note.title, note.url).font(TypeStyle.headline)
          Text(verbatim: note.text).lineSpacing(3).foregroundStyle(Ink.passage)
        }
      }
      if !trip.stops.isEmpty {
        Divider()
        Text("Along the way").font(TypeStyle.readingRow)
        ForEach(trip.stops) { stop in
          VStack(alignment: .leading, spacing: Measure.tight) {
            link(stop.name, stop.googleMaps(in: travel.region)?.absoluteString)
              .font(TypeStyle.headline)
            if !stop.note.isEmpty { Text(verbatim: stop.note).lineSpacing(3) }
          }
        }
        Text("Place names open in Google Maps.").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      }
    case .season:
      if !details.photos.isEmpty {
        DiscoveryGallery(photos: details.photos, credits: details.images, source: item.meta?.link,
          current: $overview, identifier: "Destination photos")
      }
      Text(item.title).font(TypeStyle.readingRow)
      passage(item.body)
      if let season = travel.season { passage(season) }
      link("Seasonal guide", travel.seasonUrl)
    case .sources:
      Text(trip.title).font(TypeStyle.readingRow)
      if let checked = LibraryGroup.date(travel.checked) {
        Text("Checked " + checked.formatted(date: .long, time: .omitted))
          .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
      let gaps = trip.gaps + trip.stops.filter { $0.location == nil }.map { "Map location · " + $0.name }
      if !gaps.isEmpty {
        DisclosureGroup("What Bok couldn’t verify") {
          VStack(alignment: .leading, spacing: Measure.gap) {
            ForEach(gaps.indices, id: \.self) { i in Text(verbatim: gaps[i]) }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, Measure.inset)
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }.frame(minHeight: Measure.hit)
      }
      link(trip.title, trip.url)
      if item.meta?.link != trip.url { link(item.source, item.meta?.link) }
      ForEach(trip.visit.indices, id: \.self) { i in link(trip.visit[i].title, trip.visit[i].url) }
      if let route = trip.track { link("Published track · GPX", route.url) }
      ForEach(trip.stops) { stop in
        if stop.url != trip.url { link(stop.name, stop.url) }
        link(stop.name + " · Coordinates", stop.locationUrl)
      }
      ForEach(trip.gallery.indices, id: \.self) { i in link(trip.gallery[i].title, trip.gallery[i].source) }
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
        }.buttonStyle(.plain).accessibilityHint("Opens an editable question")
      }
      Button("Ask your own question", systemImage: "bubble.left") {
        question = ""; panel = nil
      }.frame(minHeight: Measure.hit)
    }
  }
}
