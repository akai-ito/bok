import Foundation

private func mapQuery(_ link: URL) -> [URLQueryItem]? {
  guard AnswerMedia.canEmbed(link), link.host?.lowercased() == "maps.apple.com",
    let components = URLComponents(
      string: link.absoluteString.replacingOccurrences(of: "+", with: "%20")),
    let items = components.queryItems,
    Set(items.map(\.name)).count == items.count
  else { return nil }
  return items
}

/// A pinned answer always has coordinates, including when opened in Maps.
public struct AnswerPlace: Sendable, Identifiable, Hashable {
  public let id: URL
  public let name: String
  public let latitude: Double
  public let longitude: Double

  public init?(_ link: URL) {
    guard let query = mapQuery(link),
      let name = query.first(where: { $0.name == "q" })?.value?
        .trimmingCharacters(in: .whitespacesAndNewlines),
      (1...100).contains(name.count),
      let pair = query.first(where: { $0.name == "ll" })?.value?
        .split(separator: ",", omittingEmptySubsequences: false), pair.count == 2,
      let latitude = Double(pair[0].trimmingCharacters(in: .whitespaces)),
      let longitude = Double(pair[1].trimmingCharacters(in: .whitespaces)),
      (-90...90).contains(latitude), (-180...180).contains(longitude)
    else { return nil }
    id = link
    self.name = name
    self.latitude = latitude
    self.longitude = longitude
  }

  public static func pins(in links: [URL]) -> [AnswerPlace] {
    var places: [AnswerPlace] = []
    for link in links {
      guard let pin = AnswerPlace(link),
        !places.contains(where: { $0.latitude == pin.latitude && $0.longitude == pin.longitude })
      else { continue }
      places.append(pin)
    }
    return places
  }
}

/// A request for a named public venue. Unqualified names and map categories
/// stay links. Search must identify one matching POI before a pin can appear.
public struct AnswerVenue: Hashable, Sendable {
  public let link: URL
  public let name: String
  public let address: String
  public var query: String { "\(name), \(address)" }

  /// Maps sometimes parses a full street address as the business name. Also
  /// search by locality, but validate every result against the original address.
  public var localityQuery: String? {
    let fields = address.split(separator: ",", maxSplits: 1)
    guard fields.count == 2, fields[0].contains(where: \.isNumber) else { return nil }
    let locality = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
    guard locality.contains(where: \.isLetter) else { return nil }
    return "\(name), \(locality)"
  }

  private static func words(_ text: String) -> [String] {
    text.folding(
      options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
      .replacingOccurrences(of: "’", with: "")
      .replacingOccurrences(of: "'", with: "")
      .replacingOccurrences(of: "&", with: " and ")
      .split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }

  private static let categories: Set<String> = [
    "a", "an", "the", "all", "best", "local", "popular", "top", "nearby", "cheap", "fun", "free",
    "breakfast", "dinner", "brunch", "lunch", "food", "pizza", "coffee", "drinks", "shops",
    "bars", "bar", "cafe", "cafes", "hotels", "hotel", "restaurants", "restaurant", "park", "parks",
    "gallery", "galleries", "museums", "museum", "attractions", "sights", "venues", "places",
    "things", "to", "do", "home", "work", "house", "apartment", "office", "my", "me",
    "near", "in", "and", "private", "address", "current", "location", "shop", "pub", "pubs",
  ]

  public init?(_ url: URL) {
    link = url
    guard let items = mapQuery(url), items.allSatisfy({ ["q", "address"].contains($0.name) }),
      let q = items.first(where: { $0.name == "q" })?.value,
      q.count <= 260, url.path == "/" || url.path.isEmpty
    else { return nil }
    let parts = q.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
    name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
    var area = items.first(where: { $0.name == "address" })?.value?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if parts.count == 2 {
      let city = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
      let fields = area.split(separator: ",").map { Self.words(String($0)) }
      if !city.isEmpty && !fields.contains(Self.words(city)) {
        area += area.isEmpty ? city : ", " + city
      }
    }
    // A park entrance or junction rarely matches a postal address. For these
    // directions only, identify the named POI in the stated city instead.
    let components = area.split(separator: ",", maxSplits: 1)
    if components.count == 2, let junction = components.first, junction.first?.isNumber == false,
      (junction.contains(" & ") || junction.localizedCaseInsensitiveContains(" and ")
       || junction.localizedCaseInsensitiveContains(" at ")) {
      area = components[1].trimmingCharacters(in: .whitespacesAndNewlines)
    }
    address = area
    let terms = Self.words(name)
    guard (2...100).contains(name.count), (2...160).contains(address.count),
      terms.contains(where: { !Self.categories.contains($0) && $0.contains(where: \.isLetter) }),
      address.contains(where: \.isLetter), !query.contains(where: \.isNewline),
      !query.contains("@"), !query.contains("://"),
      !["near me", "my location", "current location", "nearby", "home", "work", "here"]
        .contains(Self.words(address).joined(separator: " "))
    else { return nil }
  }

  public static func requests(in links: [URL], allowLookup: Bool) -> [AnswerVenue] {
    guard allowLookup else { return [] }
    var seen = Set<[String]>()
    var venues: [AnswerVenue] = []
    for link in links {
      guard let venue = AnswerVenue(link), seen.insert(words(venue.query)).inserted else { continue }
      venues.append(venue)
      if venues.count == 8 { break }
    }
    return venues
  }

  public static func sameName(_ lhs: String, _ rhs: String) -> Bool {
    func normalized(_ text: String) -> String {
      let tokens = words(text)
      if tokens.first == "the", tokens.count >= 3 { return tokens.dropFirst().joined() }
      return tokens.joined()
    }
    return normalized(lhs) == normalized(rhs)
  }

  public typealias Candidate = (name: String, address: String, latitude: Double, longitude: Double)

  private static func location(_ text: String) -> String {
    let abbreviations = [
      "street": "st", "avenue": "ave", "boulevard": "blvd", "road": "rd", "drive": "dr",
      "lane": "ln", "west": "w", "east": "e", "north": "n", "south": "s",
      "first": "1st", "second": "2nd", "third": "3rd", "fourth": "4th",
      "fifth": "5th", "sixth": "6th", "seventh": "7th", "eighth": "8th", "ninth": "9th",
    ]
    return " " + words(text).map { abbreviations[$0] ?? $0 }.joined(separator: " ") + " "
  }

  public static func domain(_ url: URL?) -> String? {
    guard let host = url?.host?.lowercased(), !host.isEmpty else { return nil }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  /// MapKit can list two internal records for one public venue. A shared
  /// location alone is insufficient, e.g. two shops in a station.
  public static func sameListing(_ lhs: Candidate, _ rhs: Candidate, site: URL?, other: URL?) -> Bool {
    guard let domain = domain(site), domain == Self.domain(other) else { return false }
    return sameName(lhs.name, rhs.name) && location(lhs.address) == location(rhs.address)
      && lhs.address.contains(where: \.isNumber)
  }

  /// A familiar name followed by a branch street may differ from Apple's
  /// full name. Require the street, a distinctive name prefix and the official
  /// domain on that exact recommendation. The city check still applies.
  public func matchListing(_ candidate: Candidate, site: URL?, linked: Set<String>) -> AnswerPlace? {
    if Self.sameName(name, candidate.name) { return match([candidate]) }
    guard let domain = Self.domain(site), linked.contains(domain) else { return nil }
    let terms = Self.words(name).drop(while: { $0 == "the" })
    let formal = Self.words(candidate.name).drop(while: { $0 == "the" })
    guard terms.count >= 3, let first = terms.first, first.count >= 3,
      !Self.categories.contains(first), formal.first?.hasPrefix(first) == true,
      Self.location(candidate.address).contains(Self.location(terms.dropFirst().joined(separator: " ")))
    else { return nil }
    return match([(name, candidate.address, candidate.latitude, candidate.longitude)])
  }

  public func match(_ candidates: [Candidate]) -> AnswerPlace? {
    let components = address.split(separator: ",").map { Self.location(String($0)) }.filter { $0 != "  " }
    var result: AnswerPlace?
    for item in candidates {
      guard Self.sameName(item.name, name) else { continue }
      // A street can share its name with the city. Match each part separately.
      var actual = Self.location(item.address)
      let matches = components.allSatisfy { part in
        guard let range = actual.range(of: part) else { return false }
        actual.replaceSubrange(range, with: " ")
        return true
      }
      guard matches else { continue }
      if let result {
        if result.latitude != item.latitude || result.longitude != item.longitude { return nil }
        continue
      }
      var url = URLComponents()
      url.scheme = "https"
      url.host = "maps.apple.com"
      url.path = "/"
      url.queryItems = [
        URLQueryItem(name: "q", value: item.name),
        URLQueryItem(name: "ll", value: "\(item.latitude),\(item.longitude)"),
      ]
      url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
      if let link = url.url { result = AnswerPlace(link) }
    }
    return result
  }
}

public struct AnswerWeather: Sendable {
  public let icon: String
  public let summary: String

  public init?(_ line: String) {
    guard let symbol = line.first, line.dropFirst().first?.isWhitespace == true else { return nil }
    switch String(symbol).replacingOccurrences(of: "\u{FE0F}", with: "") {
    case "☀": icon = "sun.max.fill"
    case "🌤", "⛅": icon = "cloud.sun.fill"
    case "🌥", "☁": icon = "cloud.fill"
    case "🌦": icon = "cloud.sun.rain.fill"
    case "🌧": icon = "cloud.rain.fill"
    case "⛈", "🌩": icon = "cloud.bolt.rain.fill"
    case "❄", "🌨": icon = "cloud.snow.fill"
    case "🌫": icon = "cloud.fog.fill"
    case "🌬": icon = "wind"
    default: return nil
    }
    summary = line.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
    if summary.isEmpty { return nil }
  }
}
