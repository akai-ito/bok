import ParallaxLogic
import SwiftUI

private extension EnvironmentValues {
  @Entry var discoveryTrail: [String] = []
}

/// Resolve from the current shelf even if this page came from Saved or a conversation.
struct ProfileReading: View {
  let item: Item
  let details: DiscoveryDetails
  let ask: (String) -> Void
  @Environment(Session.self) private var session
  @Environment(\.discoveryTrail) private var trail
  @State private var selected: Item?

  private var key: String { item.meta?.origin ?? item.id }
  private var destinations: [ProfileDestination] {
    let shelf = session.findings
    guard let current = shelf.first(where: { $0.id == key }),
      current.meta?.reading != "hidden", current.meta?.restricted != true,
      let links = current.meta?.discovery?.relatedProfiles else { return [] }
    return links.compactMap { link in
      guard link.id != key, !trail.contains(link.id),
        let target = shelf.first(where: { $0.id == link.id }),
        target.meta?.reading != "hidden", target.meta?.state != "dismissed",
        target.meta?.restricted != true else { return nil }
      return ProfileDestination(link: link, item: target)
    }
  }

  var body: some View {
    let targets = destinations
    VStack(alignment: .leading, spacing: Measure.content) {
      if let company = details.company {
        CompanyReading(item: item, details: details, company: company,
          targets: targets, open: { selected = $0 })
      } else if let tool = details.technology {
        TechnologyReading(item: item, details: details, tool: tool,
          targets: targets, open: { selected = $0 })
      } else if let restaurant = details.restaurant {
        RestaurantReading(item: item, details: details, place: restaurant, ask: ask)
      } else if let guide = details.guide {
        GuideReading(item: item, details: details, guide: guide)
          .id(guide.checked)
      }
      let other = targets.filter { $0.link.role != "maker" }
      if !other.isEmpty {
        VStack(alignment: .leading, spacing: 0) {
          Text("Also in Discoveries").font(TypeStyle.headline).accessibilityAddTraits(.isHeader)
            .padding(.bottom, Measure.gap)
          ForEach(other) { destination in
            ReaderRow(title: destination.item.title, icon: destination.symbol,
              detail: destination.caption) { selected = destination.item }
            Divider()
          }
        }
      }
      // Restaurant sources, menus and questions follow the selected branch.
      if details.restaurant == nil {
        DiscoveryNotes(item: item, details: details,
          checked: details.company?.checked ?? details.technology?.checked ?? details.guide?.checked ?? "",
          gaps: details.company?.gaps ?? details.technology?.gaps ?? details.guide?.gaps ?? [], ask: ask)
      }
    }.tint(Ink.Data.water).frame(maxWidth: .infinity, alignment: .leading)
      .sheet(item: $selected) { target in
        NavigationStack {
          if let visible = destinations.first(where: { $0.id == target.id }) {
            FindingPage(item: visible.item)
              .navigationBarTitleDisplayMode(.inline)
              .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                  Button("Close discovery", systemImage: "xmark") { selected = nil }
                }
              }
          } else {
            ContentUnavailableView("Discovery unavailable", systemImage: "book.closed")
          }
        }
        .environment(\.discoveryTrail, trail + [key])
        .presentationDetents([.fraction(0.82), .large])
        .presentationDragIndicator(.visible)
      }
  }
}

struct ProfileDestination: Identifiable {
  let link: ProfileLink
  let item: Item
  var id: String { item.id }
  var symbol: String {
    switch item.meta?.category {
    case "company": "building.2"
    case "technology": "cpu"
    case "venue": "mappin.and.ellipse"
    case "restaurant": "fork.knife"
    case "event": "calendar"
    case "activity": "figure.run"
    case "workshop": "graduationcap"
    case "service": "list.bullet.rectangle"
    default: "doc.text"
    }
  }
  var caption: String {
    switch link.role {
    case "alternative": "Another option"
    case "mentions", "mentionedBy": link.context
    default: item.meta?.hook ?? ""
    }
  }
}

struct ProfileGallery: View {
  let item: Item
  let details: DiscoveryDetails
  let entries: [ProfileEntry]
  var targets: [ProfileDestination] = []
  var open: ((Item) -> Void)?
  @State private var current: URL?

  var body: some View {
    let media = entries.flatMap(\.pictures)
    let credits = media + details.images
    let photos = DiscoveryDetails.photos(credits)
    if !photos.isEmpty {
      VStack(alignment: .leading, spacing: Measure.gap) {
        DiscoveryGallery(photos: photos, credits: credits, source: item.meta?.link,
          current: $current, identifier: "Profile gallery", showExpand: true,
          fit: details.technology != nil)
        let url = current ?? photos.first?.url
        if let entry = entries.first(where: { entry in
          entry.pictures.contains { $0.url == url?.absoluteString }
        }) {
          if let target = targets.first(where: {
            $0.link.role == "product" && ($0.item.title == entry.title || $0.item.meta?.topic == entry.title)
          }), let open {
            Button { open(target.item) } label: {
              HStack {
                Text(verbatim: entry.title).font(TypeStyle.headline)
                Image(systemName: "chevron.up").font(.caption)
              }.frame(minHeight: Measure.hit)
            }.accessibilityIdentifier("Open product discovery")
              .accessibilityHint("Opens the full discovery here")
          } else {
            ReaderLink(title: entry.title, raw: entry.url)
          }
          if entry.views?.isEmpty == false, let photo = photos.first(where: { $0.url == url }) {
            Text(verbatim: photo.caption).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          } else {
            Text(verbatim: entry.detail).font(TypeStyle.detail).foregroundStyle(Ink.secondary).lineSpacing(2)
          }
        }
      }
    } else if let request = item.publisherPreview {
      VenuePhoto(request: request).id(request)
    }
  }
}

struct ProfileFinding: View {
  let entry: ProfileEntry
  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      Text(verbatim: entry.title).font(.system(.title3, design: .serif, weight: .semibold))
        .accessibilityAddTraits(.isHeader)
      ReaderPassage(text: entry.detail)
    }.padding(.leading, Measure.content)
      .overlay(alignment: .leading) { Capsule().fill(Ink.Data.water.opacity(0.6)).frame(width: 2) }
  }
}

struct ProfileSection: View {
  let title: String
  let symbol: String
  let entries: [ProfileEntry]
  var preview: String?
  @State private var showing = false

  var body: some View {
    if !entries.isEmpty {
      ReaderRow(title: title, icon: symbol, detail: preview) { showing = true }
      Divider()
        .sheet(isPresented: $showing) {
          ReaderSheet(title: title, large: entries.count > 3) {
            ForEach(entries.indices, id: \.self) { i in
              if i != 0 { Divider() }
              let entry = entries[i]
              VStack(alignment: .leading, spacing: Measure.gap) {
                if let date = entry.date, let status = entry.status {
                  let day = LibraryGroup.date(date)?.formatted(date: .long, time: .omitted) ?? date
                  Text(status.capitalized + "  ·  " + day)
                    .font(TypeStyle.filter).foregroundStyle(Ink.Figure.gold)
                }
                HStack(alignment: .center, spacing: Measure.content) {
                  if let photo = DiscoveryDetails.photos(entry.pictures).first {
                    ProfilePhoto(photo: photo, credit: entry.art?.source)
                  }
                  ReaderLink(title: entry.title, raw: entry.url)
                }
                ReaderPassage(text: entry.detail)
              }
            }
          }
        }
    }
  }
}

private struct ProfilePhoto: View {
  let photo: AnswerMedia
  let credit: String?
  @State private var expanded: UIImage?
  var body: some View {
    WebPhoto(item: photo, compact: true, open: { expanded = $0 })
      .frame(width: 68, height: 68)
      .clipShape(.rect(cornerRadius: Measure.inset))
      .fullScreenCover(isPresented: Binding(get: { expanded != nil },
        set: { if !$0 { expanded = nil } })) {
        if let expanded { ArtworkViewer(image: expanded, caption: photo.caption, credit: credit) }
      }
  }
}
