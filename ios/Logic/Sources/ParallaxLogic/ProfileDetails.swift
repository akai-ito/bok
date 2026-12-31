import Foundation

public struct ProfileLink: Decodable, Sendable, Identifiable {
  public let id, role, context, url: String
}

public struct ProfileEntry: Decodable, Sendable {
  public let title, detail, url: String
  public let status, date, time, audio: String?
  public let art: DiscoveryDetails.Reference?
  public let views: [DiscoveryDetails.Reference]?

  public var pictures: [DiscoveryDetails.Reference] {
    [art].compactMap { $0 } + (views ?? [])
  }

  public var sample: URL? {
    guard let audio, let url = URL(string: audio), AnswerMedia.canEmbed(url),
      url.query == nil, ["wav", "mp3"].contains(url.pathExtension.lowercased()) else { return nil }
    return url
  }
}

public struct CompanyDetails: Decodable, Sendable {
  public let label, checked: String
  public let gaps: [String]
  public let finding, listing: ProfileEntry?
  public let products, work, people, business, news, connections: [ProfileEntry]
  public let finance: Results?

  public struct Results: Decodable, Sendable {
    public let currency, period, unit, url: String
    public let revenue: Double
    public let netIncome, growth, grossProfit: Double?
    public let segments: [Segment]?

    public struct Segment: Decodable, Sendable {
      public let title: String
      public let revenue: Double
      public let grossProfit: Double?
    }

    public func shares(profit: Bool) -> [Double] {
      guard let segments, let total = profit ? grossProfit : revenue, total > 0 else { return [] }
      let amounts = segments.compactMap { profit ? $0.grossProfit : $0.revenue }
      guard amounts.count == segments.count, amounts.count > 1,
        amounts.allSatisfy({ $0 >= 0 }), abs(amounts.reduce(0, +) - total) <= total * 0.002
      else { return [] }
      return amounts.map { $0 / total }
    }

    public func amount(_ value: Double) -> String {
      let millions = unit == "billion" ? value * 1_000 : value
      let large = abs(millions) >= 1_000
      let figure = large ? millions / 1_000 : millions
      return currency + " " + figure.formatted(.number.precision(.significantDigits(1...4)))
        + (large ? "bn" : "m")
    }
  }
}

public struct TechnologyDetails: Decodable, Sendable {
  public let label, edition, checked: String
  public let gaps: [String]
  public let finding, maker, demo: ProfileEntry?
  public let examples, samples, options, steps, alternatives, connections: [ProfileEntry]
}
