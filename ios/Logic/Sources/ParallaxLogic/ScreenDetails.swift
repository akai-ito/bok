import Foundation

public struct FilmDetails: Decodable, Sendable {
  public let kind, year, genre, duration, certificate, start, credits, checked: String
  public let trailer: String?
  public let cast, gaps: [String]
  public let ratings: [Rating]
  public let watch: [Service]
  public let order: [Part]
  public let related: [Related]

  public struct Rating: Decodable, Sendable {
    public let title, score, url: String
  }
  public struct Service: Decodable, Sendable {
    public let title, offer, url: String
  }
  public struct Part: Decodable, Sendable {
    public let title, year, duration, url: String
  }
  public struct Related: Decodable, Sendable {
    public let title, connection, url: String
  }

  public var format: String {
    switch kind {
    case "series": "TV series"
    case "collection": "Film series"
    default: "Film"
    }
  }
}

public struct FestivalDetails: Decodable, Sendable {
  public let place, checked: String
  public let gaps: [String]
  public let edition: Edition?
  public let programme: Programme?
  public let entries: Entries?

  // Festival calendars name a day at the venue. Do not shift that day when
  // displaying it in another time zone.
  public static func day(_ raw: String?) -> String? {
    guard let raw, let date = try? Date(raw, strategy: .iso8601.year().month().day()) else {
      return nil
    }
    var style = Date.FormatStyle.dateTime.day().month(.abbreviated).year()
    style.timeZone = .gmt
    return date.formatted(style)
  }

  public struct Edition: Decodable, Sendable {
    public let year: Int
    public let start, end, tickets: String?
    public let visit, venue, url: String
    public var dates: String {
      guard let startLabel = FestivalDetails.day(start) else { return String(year) }
      guard start != end, let endLabel = FestivalDetails.day(end) else { return startLabel }
      return startLabel + " – " + endLabel
    }
    public func ticketLink(on date: Date) -> String? {
      guard let last = end ?? start, last >= date.ISO8601Format(.iso8601.year().month().day())
      else { return nil }
      return tickets
    }
  }

  public struct Programme: Decodable, Sendable {
    public let year: Int
    public let label, url: String
    public let picks: [Pick]
  }
  public struct Pick: Decodable, Sendable, Identifiable {
    public let title, credit, duration, about, screening, url: String
    public let detailUrl, trailer: String?
    public let sharedPage: Bool?
    public let art: DiscoveryDetails.Reference?
    public let aspect: Double?
    public var id: String { title }
    public var photo: AnswerMedia? { art.flatMap { DiscoveryDetails.photos([$0]).first } }
  }
  public struct Entries: Decodable, Sendable {
    public let year: Int
    public let url, eligibility, note: String
    public let deadlines: [Deadline]
  }
  public struct Deadline: Decodable, Sendable {
    public let date, label, fee: String
  }
}
