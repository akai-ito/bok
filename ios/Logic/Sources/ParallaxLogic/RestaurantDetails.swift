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
  }

  public let cuisine, checked: String
  public let branches: [Branch]
  public let preferred: String?

  public func branch(_ selection: String?) -> Branch? {
    branches.first { $0.id == (selection ?? preferred) } ?? branches.first
  }
}
