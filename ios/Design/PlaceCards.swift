import MapKit
import ParallaxLogic
import SwiftUI

/// Text and pins for one answer share Apple's original place records. The
/// coordinates are for drawing the map; they don't identify a business.
@MainActor @Observable final class PlaceCards {
  var showing: MKMapItem?
  var unconfirmed: URL?
  private(set) var opening: URL?
  private var records: [URL: MKMapItem] = [:]
  @ObservationIgnored private var requests: [URL: Task<Void, Never>] = [:]

  @ObservationIgnored private var sites: [URL: Set<String>] = [:]

  func associate(_ links: [URL]) {
    let venues = AnswerVenue.requests(in: links, allowLookup: true)
    guard venues.count == 1 else { return }
    let hosts = links.filter { AnswerMedia.canEmbed($0) && $0.host != "maps.apple.com" }
      .compactMap(AnswerVenue.domain)
    sites[venues[0].link, default: []].formUnion(hosts)
  }

  func open(_ link: URL) -> Bool {
    guard AnswerVenue(link) != nil || AnswerPlace(link) != nil else { return false }
    opening = link
    Task {
      await resolve(link)
      guard opening == link else { return }
      opening = nil
      if let item = records[link] { showing = item } else { unconfirmed = link }
    }
    return true
  }

  func record(_ link: URL) async -> MKMapItem? {
    await resolve(link)
    return records[link]
  }

  private func resolve(_ link: URL) async {
    if records[link] != nil { return }
    if let pending = requests[link] { await pending.value; return }
    let task = Task { @MainActor in
      defer { requests[link] = nil }
      guard let item = await search(link) else { return }
      records[link] = item
    }
    requests[link] = task
    await task.value
  }

  func pin(for venue: AnswerVenue) async -> AnswerPlace? {
    await resolve(venue.link)
    guard let item = records[venue.link], let candidate = Self.candidate(item),
      let pin = venue.matchListing(candidate, site: item.url, linked: sites[venue.link] ?? []) else { return nil }
    records[pin.id] = item
    return pin
  }

  private static func candidate(_ item: MKMapItem) -> AnswerVenue.Candidate? {
    guard !item.isCurrentLocation, item.identifier != nil,
      let name = item.name, let address = item.address?.fullAddress else { return nil }
    let point = item.location.coordinate
    return (name, address, point.latitude, point.longitude)
  }

  private func search(_ link: URL) async -> MKMapItem? {
    let request = MKLocalSearch.Request()
    request.resultTypes = .pointOfInterest
    let venue = AnswerVenue(link)
    let pin = AnswerPlace(link)
    if let venue {
      request.naturalLanguageQuery = venue.query
    } else if let pin {
      request.naturalLanguageQuery = pin.name
      request.region = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: pin.latitude, longitude: pin.longitude),
        latitudinalMeters: 500, longitudinalMeters: 500)
    } else {
      return nil
    }

    let results = await find(request)
    let matches = matching(results, venue: venue, pin: pin)
    if matches.count == 1 { return matches.first }
    guard matches.isEmpty, let venue, !Task.isCancelled else { return nil }
    if let query = venue.localityQuery {
      request.naturalLanguageQuery = query
    } else if results.count == 1, let building = results.first, Self.candidate(building) != nil {
      // A city-wide query can return the building. Look inside that area for
      // the requested venue and still require the original name and locality.
      request.naturalLanguageQuery = venue.name
      request.region = MKCoordinateRegion(
        center: building.location.coordinate, latitudinalMeters: 1400, longitudinalMeters: 1400)
    } else {
      return nil
    }
    let nearby = matching(await find(request), venue: venue, pin: nil)
    return nearby.count == 1 ? nearby.first : nil
  }

  private func find(_ request: MKLocalSearch.Request) async -> [MKMapItem] {
    let search = MKLocalSearch(request: request)
    let deadline = Task {
      try await Task.sleep(for: .seconds(5))
      search.cancel()
    }
    defer { deadline.cancel() }
    return (try? await search.start().mapItems) ?? []
  }

  private func matching(
    _ items: [MKMapItem], venue: AnswerVenue?, pin: AnswerPlace?
  ) -> [MKMapItem] {
    var matches: [MKMapItem.Identifier: MKMapItem] = [:]
    for item in items {
      guard let id = item.identifier, let result = Self.candidate(item) else { continue }
      if let venue {
        guard venue.matchListing(result, site: item.url, linked: sites[venue.link] ?? []) != nil
        else { continue }
      } else if let pin {
        let point = CLLocation(latitude: pin.latitude, longitude: pin.longitude)
        guard AnswerVenue.sameName(pin.name, result.name), item.location.distance(from: point) <= 150
        else { continue }
      }
      let duplicate = matches.values.contains { prior in
        guard let other = Self.candidate(prior) else { return false }
        return AnswerVenue.sameListing(result, other, site: item.url, other: prior.url)
      }
      if !duplicate { matches[id] = item }
    }
    return Array(matches.values)
  }
}

/// Both the surface and the sources list use the same handling for place links.
struct PlaceCardPresenter: ViewModifier {
  @Bindable var cards: PlaceCards

  func body(content: Content) -> some View {
    content
      .mapItemDetailSheet(item: $cards.showing, displaysMap: true)
      .alert("Couldn’t identify a single place", isPresented: Binding(
        get: { cards.unconfirmed != nil }, set: { if !$0 { cards.unconfirmed = nil } }
      ), presenting: cards.unconfirmed) { url in
        Button("Open original Maps link") { UIApplication.shared.open(url) }
        Button("Cancel", role: .cancel) {}
      }
  }
}
