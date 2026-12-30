import Foundation

public struct TravelDetails: Decodable, Sendable {
  public let region, checked: String
  public let season, seasonUrl: String?
  public let experiences: [Outing]

  public struct Stop: Decodable, Identifiable, Sendable {
    public let name, note, url: String
    public let aliases: [String]
    public let photo: DiscoveryDetails.Reference?
    public let point: [Double]?
    public let locationUrl: String?
    public var id: String { name }

    public var location: [Double]? {
      guard let point, locationUrl != nil, TravelDetails.valid(point) else { return nil }
      return point
    }

    public func googleMaps(in region: String) -> URL? {
      var link = URLComponents(string: "https://www.google.com/maps/search/")
      link?.queryItems = [
        URLQueryItem(name: "api", value: "1"),
        URLQueryItem(name: "query", value: name + ", " + region),
      ]
      let encoded = link?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
      link?.percentEncodedQuery = encoded
      return link?.url
    }
  }

  public struct Visit: Decodable, Sendable {
    public let title, text, url: String
  }

  static func valid(_ point: [Double]) -> Bool {
    point.count == 2 && (-90...90).contains(point[0]) && (-180...180).contains(point[1])
  }

  public struct Track: Decodable, Sendable {
    public let url: String
    public let points: [[Double]]
    public let elevations: [Double]?
    public let terrain: Bool?

    public var path: [[Double]] {
      points.count >= 3 && points.allSatisfy(TravelDetails.valid) ? points : []
    }

    /// Elevation samples can be unevenly spaced along the published track.
    public var profile: [(km: Double, metres: Double)] {
      let path = self.path
      guard let elevations, elevations.count > 1, elevations.count <= path.count else { return [] }
      var cumulative = [0.0]
      var length = 0.0
      for (a, b) in zip(path, path.dropFirst()) {
        let lat = (a[0] + b[0]) * .pi / 360
        length += 111.195 * hypot(b[0] - a[0], (b[1] - a[1]) * cos(lat))
        cumulative.append(length)
      }
      guard length > 0 else { return [] }
      return elevations.enumerated().map { i, value in
        let idx = Double(i * (path.count - 1)) / Double(elevations.count - 1)
        return (cumulative[Int(idx.rounded(.toNearestOrEven))], value)
      }
    }
  }

  public struct Outing: Decodable, Identifiable, Sendable {
    public let label, title, about, url: String
    public let facts, gaps: [String]
    public let stops: [Stop]
    public let visit: [Visit]
    public let photos: [DiscoveryDetails.Reference]
    public let track: Track?
    public var id: String { label }
    public var gallery: [DiscoveryDetails.Reference] { stops.compactMap(\.photo) + photos }
    public func subject(of image: URL?) -> Stop? {
      guard let image else { return nil }
      return stops.first { $0.photo?.url == image.absoluteString }
    }
  }
}
