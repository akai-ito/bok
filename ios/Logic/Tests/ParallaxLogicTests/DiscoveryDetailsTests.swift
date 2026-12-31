import Foundation
import ParallaxLogic
import Testing

@Test func discoveryPreservesOriginsAndKeepsOnlyAttributablePhotos() throws {
  let raw = """
    {"origins":["m1","m2"],"references":[{"title":"Menu","url":"https://example.org/menu"}],
     "images":[
       {"title":"Courtyard","url":"https://images.example.org/c.jpg","source":"https://example.org/gallery"},
       {"title":"Duplicate","url":"https://images.example.org/c.jpg","source":"https://example.org/gallery"},
       {"title":"Unsafe","url":"http://localhost/c.jpg","source":"https://example.org/inner"},
       {"title":"No credit","url":"https://images.example.org/d.jpg","source":"file:///example"}],
     "followUps":[" Check times ", "", "Check times","What is on the menu?"]}
    """
  let value = try JSONDecoder().decode(DiscoveryDetails.self, from: Data(raw.utf8))
  #expect(value.origins == ["m1", "m2"])
  #expect(value.photos.map(\.caption) == ["Courtyard"])
  #expect(value.credits?.runs.compactMap(\.link).map(\.path) == ["/gallery"])
  #expect(value.references.map(\.title) == ["Menu"])
  #expect(value.prompts == ["Check times", "What is on the menu?"])
}


@Test func discoveryPreviewUsesCheckedPublisherAndMatchingTopic() throws {
  let source = try #require(URL(string: "https://press.example.org/books/river"))
  let card = try #require(VenuePreview(topic: "River Birds", publisher: source))
  let metadata = #"<meta property="og:title" content="River Birds"><meta property="og:image" content="/cover.jpg">"#
  #expect(card.image(in: Data(metadata.utf8), from: source)?.url.lastPathComponent == "cover.jpg")
  #expect(card.image(in: Data(metadata.replacingOccurrences(of: "River Birds", with: "Unrelated").utf8), from: source) == nil)
  #expect(VenuePreview(topic: "River Birds", publisher: source.appending(queryItems: [.init(name: "id", value: "1")])) == nil)
}

@Test func publisherArtworkNeedsAnIdentifiableSubject() throws {
  let url = try #require(URL(string: "https://riverbirdsfilmfestival.example/"))
  let preview = try #require(VenuePreview(topic: "River Birds Film Festival", publisher: url))
  let body = #"<img src="/ad.jpg"><img src="/riverbirdsfilmfestival-logo.png"><img alt="" src="/river-birds-film-festival-42.jpg">"#
  #expect(preview.image(in: Data(body.utf8), from: url)?.url.lastPathComponent == "river-birds-film-festival-42.jpg")
  let unrelated = try #require(URL(string: "https://example.org"))
  #expect(preview.image(in: Data(body.utf8), from: unrelated) == nil)
  let short = try #require(URL(string: "https://riverbirds.example/"))
  let name = try #require(VenuePreview(topic: "River Birds International Film Festival", publisher: short))
  let head = #"<meta property="og:image" content="/festival.jpg">"#
  #expect(name.image(in: Data(head.utf8), from: short)?.url.lastPathComponent == "festival.jpg")
}

@Test func bookKeepsCreditsAndEditionWithoutInventingExtras() throws {
  let raw = """
    {"origins":[],"images":[],"references":[],"followUps":[],
     "book":{"authors":["A. Birch","T. Reed"],"translator":"P. Lane",
     "edition":{"imprint":"Paper","format":"Cloth","isbn":"9780000000002",
     "url":"https://example.org/edition","pages":120}}}
    """
  let details = try JSONDecoder().decode(DiscoveryDetails.self, from: Data(raw.utf8))
  let book = try #require(details.book)
  #expect(book.authors == ["A. Birch", "T. Reed"])
  #expect(book.translator == "P. Lane" && book.illustrator == nil)
  #expect(book.edition.pages == 120 && book.related == nil)
}

@Test func relatedReadingKeepsTheReasonAndTheSource() throws {
  let raw = """
    {"origins":[],"images":[],"references":[],"followUps":[],
     "book":{"authors":["A. Birch"],"startingPoint":"Start with the first volume.",
     "edition":{"imprint":"Paper","url":"https://example.org/two"},
     "related":[{"title":"The Valley","role":"Read first","authors":["A. Birch"],
     "url":"https://example.org/one","connection":"The story starts with the journey south."}]}}
    """
  let details = try JSONDecoder().decode(DiscoveryDetails.self, from: Data(raw.utf8))
  let book = try #require(details.book)
  #expect(book.startingPoint == "Start with the first volume.")
  let first = try #require(book.related?.first)
  #expect(first.role == "Read first" && first.url.hasSuffix("/one"))
  #expect(first.connection.contains("journey") && first.authors == book.authors)
}

@Test func restaurantSelectionChangesTheEntireMapsQuery() throws {
  let raw = """
    {"origins":[],"images":[],"references":[],"followUps":[],
     "restaurant":{"preferred":"b","cuisine":"Bakery","checked":"2026-04-12","branches":[
       {"id":"a","area":"Old Town","address":"10 High St, Old Town","url":"https://example.org/a",
        "service":[],"gaps":[],"photos":[],"dishes":[],"hours":[],"ratings":[]},
       {"id":"b","area":"Port","address":"8 Quay, Port","url":"https://example.org/b",
        "service":[],"gaps":[],"photos":[],"dishes":[],"hours":[],"ratings":[]}]}}
    """
  let details = try JSONDecoder().decode(DiscoveryDetails.self, from: Data(raw.utf8))
  let place = try #require(details.restaurant)
  #expect(details.hasReader && place.branch(nil)?.id == "b")
  for branch in place.branches {
    let url = try #require(place.branch(branch.id)?.googleMaps(name: "Pâté + Salt & Rye"))
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    #expect(url.host == "www.google.com" && url.path == "/maps/search")
    #expect(items?.first?.value == "1")
    #expect(items?.last?.value == "Pâté + Salt & Rye, " + branch.address)
    #expect(!url.absoluteString.contains("+"))
  }
}

@Test func menuPhotographyChecksPublisherAndCaptions() throws {
  let url = try #require(URL(string: "https://birch.example.org/menu"))
  let request = try #require(VenuePreview(topic: "Birch", publisher: url))
  let page = """
    <meta property="og:image" content="/social.png">
    <img src="https://menu.birch.example/bread.jpg" alt="Cloche of bread">
    <img src="https://other.example/tart.jpg" alt="Lemon tart">
    <img src="/pastry.png" alt="Butter pastry">
    """
  #expect(request.menuPhotos(in: Data(page.utf8)).map(\.url.lastPathComponent) == ["bread.jpg", "pastry.png"])
}

@Test func restaurantPinsVerifyTheBuildingEvenWithUnitAndRangeNumbers() {
  let kitchen = RestaurantAddress("Unit 9, Wharf Centre, 14A Fisher's Lane, Port Z6 2TT")
  #expect(kitchen.building == "14A Fisher's Lane, Port Z6 2TT")
  #expect(kitchen.matches("14A Wharf Centre, Fisher’s Ln, Port, Z6 2TT"))
  #expect(!kitchen.matches("14B Fisher’s Lane, Port, Z6 2TT"))
  #expect(!kitchen.matches("14A Fisher’s Road, Port, Z6 2TT"))
  let shop = RestaurantAddress("24–26 Birch Place, Town, Port Z8 1XX")
  #expect(shop.matches("24 Birch Place, Port, Z8 1XX"))
  #expect(!shop.matches("24 Birch Place, Port, Z9 1XX"))
  #expect(!shop.matches("28 Birch Place, Port, Z8 1XX"))
  #expect(!shop.matches("Birch Place, Port, Z8 1XX"))
}

@Test func mapQueriesUseTradingNamesWithoutLosingBranchChecks() {
  let arch = RestaurantAddress("B5 Wharf Arches, River Terrace, Port Z5 2AB")
  #expect(arch.searches(name: "Loaf", aliases: ["Loaf Bakery"])[1] == "Loaf Bakery, Port Z5 2AB")
  #expect(arch.matches("B5 Wharf Arches, River Ter, Port, Z5 2AB", named: true))
  #expect(!arch.matches("B6 Wharf Arches, Port Z5 2AB", named: true))
  let park = RestaurantAddress("River Road, Port Z5 2AB")
  #expect(park.matches("River Rd, Port Z5 2AB", named: true))
  #expect(!park.matches("River Rd, Port Z5 2AB"))
  #expect(!park.matches("River Rd, Port Z5 2AC", named: true))
  let theatre = RestaurantAddress("11 West 23rd Street, Anywhere, NY 10011")
  #expect(theatre.matches("11 W 23rd St, Anywhere, NY 10011"))
  #expect(!theatre.matches("11 W 23rd St, Anywhere, NY 10012"))
}

@Test func travelMatchesPhotosByIdentityAcrossMissingStopsAndUnlocatedViews() throws {
  let raw = """
    {"origins":[],"images":[],"references":[],"followUps":[],
      "travel":{"region":"Coast","checked":"2026-05-01","experiences":[
        {"title":"Lakeshore","label":"Lake","url":"https://park.example.org","about":"A circuit",
        "visit":[],"facts":[],"gaps":[],"photos":[{"title":"View","url":"https://park.example.org/view.jpg","source":"https://park.example.org"}],
        "stops":[{"name":"Gate","aliases":[],"note":"","url":"https://park.example.org"},
        {"name":"Pool","aliases":[],"note":"","url":"https://park.example.org","point":[12,34],
        "locationUrl":"https://data.example.org/place",
        "photo":{"title":"Pool","url":"https://park.example.org/pool.jpg","source":"https://park.example.org"}}],
        "track":{"points":[[12,34],[12.001,34],[12.003,34]],"url":"https://park.example.org/walk.gpx",
        "elevations":[10,42,13]}}]}}
    """
  let d = try JSONDecoder().decode(DiscoveryDetails.self, from: Data(raw.utf8))
  let trip = try #require(d.travel?.experiences.first)
  let images = DiscoveryDetails.photos(trip.gallery)
  #expect(d.hasReader && images.count == 2)
  #expect(trip.subject(of: images.first?.url)?.location == [12,34])
  #expect(trip.subject(of: images.last?.url) == nil)
  let track = try #require(trip.track)
  #expect(track.profile.count == 3)
  #expect(track.profile[1].km < track.profile[2].km / 2)
}
