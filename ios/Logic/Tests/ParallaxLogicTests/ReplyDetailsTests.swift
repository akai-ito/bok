import Foundation
import ParallaxLogic
import Testing

@Test func answerPlacesAreExplicitNamedCoordinatesOnly() throws {
  let links = [
    "https://maps.apple.com/?ll=40.76,-73.98&q=Park+West",
    "https://maps.apple.com/?q=Park%20West&ll=40.76%2C-73.98",
    "https://maps.apple.com/?ll=40.75,-73.99&q=A%2BB",
    "https://maps.apple.com/?q=Park",
    "https://maps.apple.com/?ll=40,-70",
    "https://maps.apple.com/?ll=91,5&q=Out",
    "https://maps.apple.com/?ll=0,-181&q=Out",
    "https://maps.apple.com/?ll=0,NaN&q=Missing",
    "https://maps.apple.com/?ll=0,,1&q=Missing",
    "https://maps.apple.com.example.org/?ll=0,1&q=Other",
    "https://user@maps.apple.com/?ll=0,1&q=Other",
    "http://maps.apple.com/?ll=0,1&q=Other",
  ].compactMap { URL(string: $0) }
  let places = AnswerPlace.pins(in: links)
  #expect(places.map(\.name) == ["Park West", "A+B"])
  #expect(places.first?.id == links.first)
  #expect(places.first?.longitude == -73.98)
}

@Test func weatherPreservesMarkdownAndLink() throws {
  let forecast = "**8–12°C** Showers. [Forecast](https://example.org)"
  let rain = try #require(AnswerWeather("🌦️ " + forecast))
  #expect(rain.icon == "cloud.sun.rain.fill")
  #expect(rain.summary == forecast)
  #expect(AnswerWeather("☀ Sunny")?.icon == "sun.max.fill")
  #expect(AnswerWeather("🌦️") == nil)
  #expect(AnswerWeather("Weekend ☀️") == nil)
  #expect(AnswerWeather("🎡 Ferris wheel") == nil)
}

@Test func inlineRecommendationKeepsMapAndBookingLinksWithPhoto() throws {
  let markdown =
    "[Pier](https://maps.apple.com/?ll=40.76,-73.98&q=Pier) **Afternoon** [Book](https://example.org/tickets) ![View](https://img.example.org/pier.jpg)"
  let parts = AnswerMedia.split(
    try AttributedString(
      markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
  #expect(parts.items.map(\.caption) == ["View"])
  let links = parts.text.runs.compactMap(\.link)
  #expect(links.last?.path == "/tickets")
  #expect(AnswerPlace.pins(in: links).map(\.name) == ["Pier"])
}

@Test func mapLookupsAreSpecificDeduplicatedBoundedAndOptIn() throws {
  let links = [
    "https://maps.apple.com/?q=Willow+Orchard%2C+Westport",
    "https://maps.apple.com/?q=Willow%20Orchard&address=Westport",
    "https://maps.apple.com/?q=The+Pier&address=5+Bay+Street%2C+Westport",
    "https://maps.apple.com/?q=The+Pier",
    "https://maps.apple.com/?q=Willow+Orchard&address=near+me",
    "https://maps.apple.com/?q=Coffee%2C+Westport",
    "https://maps.apple.com/?q=Best+restaurants&address=Westport",
    "https://maps.apple.com/?q=Home&address=Westport",
    "https://maps.apple.com/?q=Willow+Orchard%2C+Westport&ll=500,0",
    "https://maps.apple.com/?q=Willow+Orchard&q=Other&address=Westport",
    "https://maps.apple.com/?q=&address=Westport",
    "https://maps.apple.com.example.org/?q=Willow+Orchard&address=Westport",
    "https://maps.apple.com/?q=Willow+Orchard&address=Westport&dirflg=d",
    "https://maps.apple.com/?ll=48.1,0&q=Willow+Orchard",
  ].compactMap { URL(string: $0) }
  #expect(AnswerVenue.requests(in: links, allowLookup: false).isEmpty)
  let venues = AnswerVenue.requests(in: links, allowLookup: true)
  #expect(venues.map(\.query) == ["Willow Orchard, Westport", "The Pier, 5 Bay Street, Westport"])
  let many = (1...20).compactMap { URL(string: "https://maps.apple.com/?q=Pier+\($0),+Westport") }
  #expect(AnswerVenue.requests(in: many, allowLookup: true).count == 8)
}

@Test func mapPinsRequireOneMatchingNameAndLocation() throws {
  let url = try #require(URL(string: "https://maps.apple.com/?q=Oak+Cafe&address=5+Bay+Street,+Westport"))
  let venue = try #require(AnswerVenue.requests(in: [url], allowLookup: true).first)
  let found: AnswerVenue.Candidate = ("Oak Café", "5 Bay St, Westport, ZZ", 40.72, -72.93)
  let another: AnswerVenue.Candidate = ("Oak Café", "5 Bay St, Westport", 40.82, -72.83)
  let nearby: AnswerVenue.Candidate = ("Oak Café", "15 Bay St, Westport", 40.73, -72.92)
  let unrelated: AnswerVenue.Candidate = ("Oak Café Bakery", "5 Bay St, Westport", 40.92, -72.93)
  let elsewhere: AnswerVenue.Candidate = ("Oak Café", "5 Bay St, Westportville", 11.12, -72.93)
  #expect(venue.match([]) == nil)
  #expect(venue.match([found, another]) == nil)
  #expect(venue.match([unrelated, nearby, elsewhere]) == nil)
  let pin = try #require(venue.match([nearby, unrelated, found, found]))
  #expect(pin.name == "Oak Café")
  #expect(pin.longitude == found.longitude)
  #expect(AnswerPlace(pin.id) == pin)
}

@Test func venueLocationCombinesStreetWithCityAndPreservesLiteralPlus() throws {
  let url = try #require(
    URL(string: "https://maps.apple.com/?q=Oak%2BStudio%2C+Bay&address=25+Bay+Road"))
  let venue = try #require(AnswerVenue.requests(in: [url], allowLookup: true).first)
  #expect(venue.query == "Oak+Studio, 25 Bay Road, Bay")
  #expect(venue.match([("Oak+Studio", "25 Bay Rd, Westport", 41.71, -71.92)]) == nil)
  let pin = try #require(venue.match([("Oak+Studio", "25 Bay Rd, Bay", 41.71, -71.92)]))
  #expect(pin.name == "Oak+Studio")
}

@Test func parkEntranceIsNotAnExactPostalAddress() throws {
  let link = try #require(URL(string:
    "https://maps.apple.com/?q=Cedar+Park&address=Bay+Road+and+Pier+Street%2C+Westport"))
  let venue = try #require(AnswerVenue.requests(in: [link], allowLookup: true).first)
  #expect(venue.query == "Cedar Park, Westport")
  #expect(venue.match([("Cedar Park", "6 Bay Rd, Westport", 41, -72)]) != nil)
  #expect(venue.match([("Cedar Park", "6 Bay Rd, Eastport", 41, -72)]) == nil)
}

@Test func venueRetainsSourceAndAcceptsPostalOrdinals() throws {
  let url = try #require(URL(string:
    "https://maps.apple.com/?q=A.B.+Coffee&address=4+Second+Avenue,+Westport"))
  let venue = try #require(AnswerVenue(url))
  #expect(venue.link == url)
  let cafe: AnswerVenue.Candidate = ("AB Coffee", "4 2nd Ave, Westport", 51.0, -1.0)
  #expect(venue.match([cafe]) != nil)
  #expect(venue.match([("AB Coffee", "14 2nd Ave, Westport", 51.1, -1.0)]) == nil)
  #expect(venue.match([("AB Coffee Express", "4 2nd Ave, Westport", 51.2, -1.0)]) == nil)
}

@Test func shorterLookupStillRequiresTheOriginalBranch() throws {
  let url = try #require(URL(string:
    "https://maps.apple.com/?q=Sycamore,+Bayton&address=23+Church+Street,+Bayton"))
  let venue = try #require(AnswerVenue(url))
  #expect(venue.localityQuery == "Sycamore, Bayton")
  #expect(venue.match([("Sycamore", "28 Church St, Bayton", 51, 0)]) == nil)
  #expect(venue.match([("Sycamore", "23 Church St, Bayton", 51, 0)]) != nil)
  let city = try #require(URL(string: "https://maps.apple.com/?q=Sycamore,+Bayton"))
  #expect(AnswerVenue(city)?.localityQuery == nil)
}

@Test func aLeadingArticleCanVaryOnMultiwordVenueNames() throws {
  let link = try #require(URL(string: "https://maps.apple.com/?q=Oak+Hill+Theatre,+Bayton"))
  let venue = try #require(AnswerVenue(link))
  #expect(venue.match([("The Oak Hill Theatre", "32 West St, Bayton", 41, 0)]) != nil)
  #expect(venue.match([("The Oak Hill Theatre", "32 West St, Westport", 41, 0)]) == nil)
  #expect(venue.match([("The Oak Hill Theatre Shop", "32 West St, Bayton", 41, 0)]) == nil)
  #expect(!AnswerVenue.sameName("The Rise", "Rise"))
}

@Test func sameBuildingRequiresMatchingNameAddressAndWebsite() throws {
  let first: AnswerVenue.Candidate = ("Camera Hall", "20 W Road, Bayton 12345", 41, 0)
  let second: AnswerVenue.Candidate = ("Camera Hall", "20 West Rd, Bayton  12345", 41.0001, 0)
  let site = try #require(URL(string: "https://www.example.org"))
  #expect(AnswerVenue.sameListing(first, second, site: site, other: URL(string: "https://example.org/")))
  #expect(!AnswerVenue.sameListing(first, second, site: nil, other: nil))
  #expect(!AnswerVenue.sameListing(first, second, site: site, other: URL(string: "https://example.net")))
  #expect(!AnswerVenue.sameListing(first, ("Other", first.address, 41, 0), site: site, other: site))
}

@Test func branchNicknameMustAgreeWithAnOfficialLinkStreetAndLocality() throws {
  let link = try #require(URL(string: "https://maps.apple.com/?q=The+Harb+First+Street,+Bayton"))
  let venue = try #require(AnswerVenue(link))
  let site = try #require(URL(string: "https://www.example.org/visit"))
  let candidate: AnswerVenue.Candidate = ("The Harbour Museum", "10 1st St, Bayton", 41, 0)
  #expect(venue.matchListing(candidate, site: site, linked: ["example.org"]) != nil)
  #expect(venue.matchListing(candidate, site: site, linked: ["example.org.uk"]) == nil)
  for location in ["10 1st St, Ridge", "10 2nd St, Bayton", "10 11th St, Bayton"] {
    #expect(venue.matchListing((candidate.name, location, 41, 0), site: site, linked: ["example.org"]) == nil)
  }
}
