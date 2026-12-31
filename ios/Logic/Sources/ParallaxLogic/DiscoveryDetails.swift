import Foundation

// Share the immutable payload. Embedding every reader inline in Item exhausts the
// iPhone stack when SwiftUI composes the conditional branches of the article.
public final class DiscoveryDetails: Decodable, Sendable {
  public struct Reference: Decodable, Sendable {
    public let title, url: String
    public let source, credit: String?
    public let illustration: Bool?
  }

  public struct Book: Decodable, Sendable {
    public struct Edition: Decodable, Sendable {
      public let imprint, url: String
      public let format, isbn: String?
      public let date, price: String?
      public let pages: Int?
    }

    public struct Related: Decodable, Sendable {
      public let role, title, connection, url: String
      public let authors: [String]
    }

    public let authors: [String]
    public let subtitle, illustrator, translator, startingPoint: String?
    public let edition: Edition
    public let sample, buy, checked: String?
    public let related: [Related]?
    public let gaps: [String]?
  }

  public let restaurant: RestaurantDetails?
  public let travel: TravelDetails?
  public let festival: FestivalDetails?
  public let film: FilmDetails?
  public let company: CompanyDetails?
  public let technology: TechnologyDetails?
  public let relatedProfiles: [ProfileLink]?
  public let event, venue, activity, workshop, service, essay: GuideDetails?
  public var guide: GuideDetails? {
    event ?? venue ?? activity ?? workshop ?? service ?? essay
  }
  public var hasReader: Bool {
    guide != nil || company != nil || technology != nil || festival != nil || film != nil || book != nil || restaurant?.branches.isEmpty == false || travel?.experiences.isEmpty == false
  }
  public let book: Book?
  public let origins: [String]
  public let references: [Reference]
  public let images: [Reference]
  public let followUps: [String]

  public var photos: [AnswerMedia] { Self.photos(images) }

  public static func photos(_ images: [Reference]) -> [AnswerMedia] {
    var seen = Set<URL>()
    return images.compactMap { image in
      guard let url = URL(string: image.url), AnswerMedia.canEmbed(url),
        let credit = image.source.flatMap(URL.init(string:)), AnswerMedia.webLink(credit),
        seen.insert(url).inserted else { return nil }
      let label = image.illustration == true ? "Illustration · " + image.title : image.title
      return AnswerMedia(url: url, caption: label, kind: .image)
    }
  }

  public var credits: AttributedString? {
    let urls = Set(photos.map(\.url))
    var value = AttributedString()
    var seen = Set<URL>()
    for image in images {
      guard let url = URL(string: image.url), urls.contains(url),
        let credit = image.source.flatMap(URL.init(string:)), AnswerMedia.webLink(credit),
        seen.insert(credit).inserted else { continue }
      if !value.characters.isEmpty { value.append(AttributedString("  ·  ")) }
      var link = AttributedString(credit.host ?? "Photo source")
      link.link = credit
      value.append(link)
    }
    return value.characters.isEmpty ? nil : value
  }

  public var prompts: [String] {
    var seen = Set<String>()
    return followUps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && seen.insert($0).inserted }
  }
}
