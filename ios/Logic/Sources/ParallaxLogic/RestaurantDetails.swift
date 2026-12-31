import Foundation

public struct RestaurantDetails: Decodable, Sendable {
  public struct Dish: Decodable, Sendable {
    public let name, description: String
    public let price: String?
  }
  public struct Hours: Decodable, Sendable {
    public let days, times: String
  }
  public struct Rating: Decodable, Sendable {
    public let provider, url: String
    public let score, scale: Double
    public let count: Int
  }
  public struct Branch: Decodable, Sendable, Identifiable {
    public let id, area, address, url: String
    public let service, gaps: [String]
    public let note, menu, menuSource, menuLabel, hoursLabel, hoursUrl: String?
    public let hours: [Hours]
    public let dishes: [Dish]
    public let ratings: [Rating]
    public let photos: [DiscoveryDetails.Reference]

    public func googleMaps(name: String) -> URL? {
      RestaurantAddress.googleMaps(name: name, address: address)
    }
  }

  public let cuisine, checked: String
  public let branches: [Branch]
  public let preferred: String?

  public func branch(_ selection: String?) -> Branch? {
    branches.first { $0.id == (selection ?? preferred) } ?? branches.first
  }
}

/// MapKit may identify the building without a suite or give the first
/// number of a street range. Keep the full address for display and directions.
public struct RestaurantAddress {
  public static func googleMaps(name: String, address: String) -> URL? {
    guard !name.isEmpty, !address.isEmpty else { return nil }
    var parts = URLComponents(string: "https://www.google.com/maps/search/")
    parts?.queryItems = [
      URLQueryItem(name: "api", value: "1"),
      URLQueryItem(name: "query", value: "\(name), \(address)"),
    ]
    let encoded = parts?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    parts?.percentEncodedQuery = encoded
    return parts?.url
  }

  public let building: String
  private let street: String
  private let locality: String

  public init(_ address: String) {
    var lines = address.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    if let first = lines.first?.lowercased(), first.hasPrefix("unit ") || first.hasPrefix("suite "),
      let index = lines.dropFirst().dropLast().firstIndex(where: { $0.first?.isNumber == true }) {
      lines.removeFirst(index)
    }
    building = lines.joined(separator: ", ")
    street = lines.first ?? ""
    locality = lines.dropFirst().joined(separator: " ")
  }

  public func matches(_ result: String) -> Bool {
    func words(_ text: String) -> [String] {
      let aliases = ["street": "st", "place": "pl", "lane": "ln", "road": "rd", "avenue": "ave"]
      return text.lowercased().replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
        .split { !$0.isLetter && !$0.isNumber }.map { aliases[String($0)] ?? String($0) }
    }
    let actual = words(result)
    let area = words(locality)
    let postal = area.suffix(2)
    let hasPostcode = postal.count == 2 && postal.allSatisfy { $0.contains(where: \.isNumber) }
    if hasPostcode {
      guard postal.allSatisfy(actual.contains) else { return false }
    } else if !area.contains(where: actual.contains) { return false }
    var terms = words(street)
    if hasPostcode, street.starts(with: /^[0-9]+\s*[-–—]\s*[0-9]+\s+/) {
      terms.remove(at: 1)
    }
    guard terms.contains(where: { $0.contains(where: \.isLetter) }),
      terms.contains(where: { $0.contains(where: \.isNumber) }) else { return false }
    return terms.allSatisfy(actual.contains)
  }
}
