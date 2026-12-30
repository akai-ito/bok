import MapKit
import ParallaxLogic
import SwiftUI

struct RestaurantReading: View {
  typealias Branch = RestaurantDetails.Branch
  let item: Item
  let details: DiscoveryDetails
  let place: RestaurantDetails
  let ask: (String) -> Void
  @Environment(\.dynamicTypeSize) private var size
  @State private var selection: String?
  @State private var panel: Panel?
  @State private var question: String?
  @State private var publisherPhotos: [AnswerMedia] = []

  private enum Panel: String, Identifiable {
    case menu = "Menu", sources = "Sources", why = "Why this?", ask = "Ask Bok"
    var id: String { rawValue }
  }

  var body: some View {
    if let branch = place.branch(selection) {
      VStack(alignment: .leading, spacing: Measure.gutter) {
        VStack(alignment: .leading, spacing: Measure.gap) {
          Text(verbatim: item.title).font(.system(.title, design: .serif, weight: .medium))
            .accessibilityAddTraits(.isHeader)
          Text(verbatim: place.cuisine).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          if place.branches.count > 1 {
            if size.isAccessibilitySize || place.branches.count > 3 {
              Menu {
                ForEach(place.branches) { option in
                  Button(option.area) { selection = option.id }
                }
              } label: {
                Label(branch.area, systemImage: "mappin.and.ellipse").frame(minHeight: Measure.hit)
              }
            } else {
              ScopeStrip(values: place.branches.map { ($0.id, $0.area) },
                selection: Binding(get: { branch.id }, set: { selection = $0 }))
            }
          }
        }

        let photos = DiscoveryDetails.photos(branch.photos + details.images)
        let gallery = photos.isEmpty ? publisherPhotos : photos
        if !gallery.isEmpty {
          RestaurantGallery(photos: gallery, credits: branch.photos + details.images, source: item.meta?.link)
            .id(gallery.map(\.url))
        }
        Text(verbatim: item.body).font(.system(.body, design: .serif))
          .foregroundStyle(Ink.passage).lineSpacing(4).textSelection(.enabled)

        if !branch.dishes.isEmpty || branch.menu != nil { menuPreview(branch) }
        Divider()
        visit(branch)
        Divider()
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Measure.gutter) { tools }.fixedSize(horizontal: true, vertical: false)
          VStack(alignment: .leading, spacing: 0) { tools }
        }
      }
      .tint(Ink.Data.water)
      .frame(maxWidth: .infinity, alignment: .leading)
      .task(id: item.id) {
        guard details.photos.isEmpty, let request = item.publisherPreview else { return }
        let found = try? await PhotoRequest.restaurantPhotos(request)
        guard !Task.isCancelled else { return }
        publisherPhotos = found ?? []
      }
      .sheet(item: $panel, onDismiss: {
        if let question { self.question = nil; ask(question) }
      }) { page in
        NavigationStack {
          ScrollView {
            VStack(alignment: .leading, spacing: Measure.content) {
              content(page, branch)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(Measure.gutter)
          }
          .navigationTitle(page.rawValue).navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("Done", systemImage: "checkmark") { panel = nil }
            }
          }
        }
        .presentationDetents(size.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible).tint(Ink.Data.water)
      }
    }
  }

  private func menuPreview(_ branch: Branch) -> some View {
    Button { panel = .menu } label: {
      VStack(alignment: .leading, spacing: Measure.inset) {
        HStack {
          Text("On the menu").font(TypeStyle.headline)
          Spacer()
          Image(systemName: "chevron.right").font(.footnote)
        }.foregroundStyle(Ink.Data.water)
        ForEach(branch.dishes.prefix(3).indices, id: \.self) { index in
          dish(branch.dishes[index], full: false)
        }
        if let label = branch.menuLabel { detail(label) }
      }.frame(minHeight: Measure.hit).contentShape(Rectangle())
    }.buttonStyle(.plain).multilineTextAlignment(.leading)
      .accessibilityIdentifier("Restaurant menu")
      .accessibilityHint("Opens the menu and dish descriptions")
  }

  private func dish(_ dish: RestaurantDetails.Dish, full: Bool) -> some View {
    VStack(alignment: .leading, spacing: Measure.tight) {
      HStack(alignment: .firstTextBaseline) {
        Text(verbatim: dish.name).font(full ? TypeStyle.readingRow : TypeStyle.body)
        Spacer(minLength: Measure.gap)
        if let price = dish.price {
          Text(verbatim: price).font(TypeStyle.detail).monospacedDigit()
        }
      }
      if full { Text(verbatim: dish.description).lineSpacing(3).foregroundStyle(Ink.passage) }
    }
  }

  private func visit(_ branch: Branch) -> some View {
    VStack(alignment: .leading, spacing: Measure.inset) {
      Text(branch.area).font(TypeStyle.readingRow).accessibilityAddTraits(.isHeader)
      let visit = branch.service.filter { $0 != "Delivery" }
      if !visit.isEmpty { Text(visit.joined(separator: " · ")).font(TypeStyle.filter) }
      if !branch.service.contains("Eat in") {
        Label("Seating unconfirmed", systemImage: "info.circle")
          .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
      if let note = branch.note { detail(note) }
      if !branch.hours.isEmpty {
        if let label = branch.hoursLabel { detail(label) }
        ForEach(branch.hours.indices, id: \.self) { index in
          let row = branch.hours[index]
          HStack(alignment: .firstTextBaseline) {
            Text(row.days)
            Spacer()
            Text(row.times).monospacedDigit()
          }.font(TypeStyle.detail)
        }
      }
      ForEach(branch.ratings, id: \.provider) { rating in
        if let url = valid(rating.url) {
          Link(destination: url) {
            HStack {
              Image(systemName: "star.fill").foregroundStyle(Ink.Figure.gold)
              Text("\(rating.score.formatted())/\(rating.scale.formatted())").fontWeight(.medium)
              Text("\(rating.provider) · \(rating.count.formatted()) reviews")
              Spacer(minLength: 0)
              Image(systemName: "arrow.up.right").font(.footnote)
            }.font(TypeStyle.detail).frame(minHeight: Measure.hit)
          }.buttonStyle(.plain).accessibilityIdentifier("Branch reviews")
        }
      }
      Text(verbatim: branch.address).font(TypeStyle.body).textSelection(.enabled)
        .accessibilityIdentifier("Branch address")
      RestaurantMap(name: item.title, branch: branch).id(branch.id)
    }
  }

  private func detail(_ value: String) -> some View {
    Text(verbatim: value).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
  }

  @ViewBuilder private var tools: some View {
    tool(.sources)
    if item.meta?.why?.isEmpty == false || !details.origins.isEmpty { tool(.why) }
    tool(.ask)
  }

  private func tool(_ value: Panel) -> some View {
    Button { panel = value } label: {
      Text(value.rawValue).font(TypeStyle.filter).frame(minHeight: Measure.hit)
        .foregroundStyle(value == .ask ? Ink.Data.water : Ink.secondary)
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
  }

  private func valid(_ raw: String?) -> URL? {
    guard let raw, let url = URL(string: raw), AnswerMedia.canEmbed(url) else { return nil }
    return url
  }

  @ViewBuilder private func link(_ title: String, _ raw: String?) -> some View {
    if let url = valid(raw) {
      Link(destination: url) {
        HStack {
          Text(verbatim: title)
          Spacer()
          Image(systemName: "arrow.up.right").font(.footnote)
        }.frame(minHeight: Measure.hit).contentShape(Rectangle())
      }.accessibilityHint(url.host ?? "")
    }
  }

  @ViewBuilder private func content(_ page: Panel, _ branch: Branch) -> some View {
    switch page {
    case .menu:
      Text(item.title + " · " + branch.area).font(TypeStyle.headline)
      if let label = branch.menuLabel { detail(label) }
      if let url = branch.menu { link("Open original menu", url) }
      ForEach(branch.dishes.indices, id: \.self) { index in
        Divider()
        dish(branch.dishes[index], full: true)
      }
    case .sources:
      Text(branch.area).font(TypeStyle.readingRow)
      if let checked = LibraryGroup.date(place.checked) {
        detail("Checked " + checked.formatted(date: .long, time: .omitted))
      }
      if !branch.gaps.isEmpty {
        DisclosureGroup("What Bok couldn’t verify") {
          VStack(alignment: .leading, spacing: Measure.gap) {
            ForEach(branch.gaps, id: \.self) { detail($0) }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, Measure.inset)
        }.frame(minHeight: Measure.hit)
      }
      link(item.title, item.meta?.link)
      if branch.url != item.meta?.link { link(branch.area + " location", branch.url) }
      if branch.menu != item.meta?.link { link("Menu", branch.menu) }
      if branch.menuSource != branch.menu, let url = valid(branch.menuSource) {
        link("Dishes · " + (url.host ?? branch.area), branch.menuSource)
      }
      if branch.hoursUrl != branch.url { link("Hours", branch.hoursUrl) }
      ForEach(branch.ratings, id: \.provider) { rating in link(rating.provider, rating.url) }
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

private struct RestaurantGallery: View {
  let photos: [AnswerMedia]
  let credits: [DiscoveryDetails.Reference]
  let source: String?
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var current: URL?
  private struct Selection: Identifiable {
    let art: AnswerMedia
    let image: UIImage
    var id: URL { art.url }
  }
  @State private var selected: Selection?

  var body: some View {
    Group {
      if photos.count == 1, let item = photos.first {
        Color.clear.aspectRatio(1.56, contentMode: .fit).overlay { card(item) }
      } else {
        GeometryReader { frame in
          let inset = max(32, frame.size.width * 0.095)
          ScrollView(.horizontal) {
            HStack(spacing: Measure.gap) {
              ForEach(photos) { item in
                card(item)
                  .frame(width: frame.size.width - inset * 2, height: frame.size.height)
                  .scrollTransition(.interactive, axis: .horizontal) { view, phase in
                    view.scaleEffect(phase.isIdentity || reduce ? 1 : 0.91)
                      .opacity(phase.isIdentity ? 1 : 0.52)
                  }.id(item.url)
              }
            }.scrollTargetLayout()
          }
          .contentMargins(.horizontal, inset, for: .scrollContent)
          .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
          .scrollPosition(id: $current, anchor: .center)
          .scrollIndicators(.hidden)
          .accessibilityIdentifier("Restaurant gallery")
        }
        .aspectRatio(1.82, contentMode: .fit)
        .padding(.horizontal, -Measure.gutter)
      }
    }
    .fullScreenCover(item: $selected) { selection in
      ArtworkViewer(image: selection.image, caption: selection.art.caption,
        credit: credits.first(where: { $0.url == selection.art.url.absoluteString })?.source ?? source)
    }
  }

  private func card(_ item: AnswerMedia) -> some View {
    WebPhoto(item: item, compact: true, open: { image in
      selected = Selection(art: item, image: image)
    })
    .background(Ink.underlay)
    .clipShape(.rect(cornerRadius: Measure.artRadius))
    .accessibilityValue("Photo \((photos.firstIndex(of: item) ?? 0) + 1) of \(photos.count)")
  }
}

private struct RestaurantMap: View {
  let name: String
  let branch: RestaurantDetails.Branch
  @State private var point: CLLocationCoordinate2D?
  @State private var searching = true
  @State private var attempt = 0

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      if let point {
        BokMap(name: name + " · " + branch.area, center: point)
          .accessibilityIdentifier("Branch map")
      } else if searching {
        WorkingLabel(title: "Finding address").frame(minHeight: Measure.hit)
      } else {
        Button("Retry map", systemImage: "arrow.clockwise") { attempt += 1 }
          .font(TypeStyle.detail).frame(minHeight: Measure.hit)
      }
      if let url = branch.googleMaps(name: name) {
        Link(destination: url) {
          HStack {
            Label("Open in Google Maps", systemImage: "map")
            Spacer()
            Image(systemName: "arrow.up.right").font(.footnote)
          }.frame(minHeight: Measure.hit).contentShape(Rectangle())
        }.accessibilityHint(branch.address).accessibilityIdentifier("Google Maps")
      }
    }
    .task(id: attempt) {
      searching = true
      defer { searching = false }
      let location = RestaurantAddress(branch.address)
      let search = MKLocalSearch.Request()
      search.naturalLanguageQuery = name + ", " + branch.address
      search.resultTypes = .pointOfInterest
      let results = try? await MKLocalSearch(request: search).start().mapItems
      guard !Task.isCancelled else { return }
      let matching = (results ?? []).filter {
        guard let title = $0.name, let address = $0.address?.fullAddress,
          location.matches(address) else { return false }
        return AnswerVenue.sameName(title, name) || AnswerVenue.sameName(title, name + " " + branch.area)
      }
      if let match = matching.first, matching.count == 1 {
        point = match.location.coordinate
        return
      }
      // Some kitchens are registered at an address without a named public POI.
      // Only place an address pin when the actual street and locality agree.
      if let request = MKGeocodingRequest(addressString: location.building),
        let results = try? await request.mapItems, !Task.isCancelled,
        results.count == 1, let match = results.first,
        let address = match.address?.fullAddress, location.matches(address) {
        point = match.location.coordinate
      }
    }
  }
}
