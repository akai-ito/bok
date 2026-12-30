import Foundation

public struct IssueSection: Decodable, Identifiable, Sendable {
  public let key, title, reason: String
  public let ids: [String]
  public var id: String { key }

  /// Keep the issue's original ordering while the reader is inside it. A missing
  /// partner never pulls an unrelated story into a pair.
  public func rows(visible: Set<String>, partners: [String: String], wide: Bool) -> [[String]] {
    var remaining = Set(ids).intersection(visible)
    var result: [[String]] = []
    for id in ids where remaining.remove(id) != nil {
      if wide, let mate = partners[id], remaining.remove(mate) != nil {
        result.append([id, mate])
      } else {
        result.append([id])
      }
    }
    return result
  }
}

public struct IssuePeriod: Decodable, Identifiable, Sendable {
  public let id: String
  public let counts: [String: Int]
}

public struct IssueConnection: Decodable, Sendable {
  public struct Part: Decodable, Identifiable, Sendable {
    public let id, date, quote, title, source: String
  }
  public let question: String
  public let parts: [Part]
}

public struct StoryEdition: Decodable, Sendable {
  public struct Photo: Decodable, Sendable {
    public let caption, credit, url, license: String
  }
  public struct Chapter: Decodable, Sendable {
    public let label, text: String
    public let title: String?
    public let images: [Int]?
    public let stops: [String]?
    public let path: [[Double]]?
    public let link, copies: Int?
  }
  public let headline, subtitle, kicker, event, checked, style, pair: String?
  public let photos: [Photo]?
  public let links: [DiscoveryDetails.Reference]?
  public let chapters: [Chapter]?
}

public struct IssueVisit: Codable, Sendable {
  public init() {}
  public var latest = ""
  public var anchor: String?
  public var week: String?
  public var chapters: [String: Int] = [:]
  public var positions: [String: Double] = [:]
  public var lastStory: String?

  public mutating func arrive(_ versions: [String: String]) -> Set<String> {
    guard let newest = versions.values.max() else { return [] }
    defer { latest = max(latest, newest) }
    return latest.isEmpty ? [] : Set(versions.filter { $0.value > latest }.keys)
  }
}
