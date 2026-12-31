import Foundation

public struct GuideDetails: Decodable, Sendable {
  public let label, checked: String
  public let byline, published: String?
  public let place, action: ProfileEntry?
  public let gaps: [String]
  public let sections: [String: [ProfileEntry]]

  public subscript(_ section: String) -> [ProfileEntry] { sections[section] ?? [] }
}

extension ProfileEntry {
  /// A session uses the venue’s wall clock. Keep the printed day even abroad.
  public func sessionDate(short: Bool = false, locale: Locale = .current) -> String {
    guard let date else { return "" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd"
    guard let day = formatter.date(from: date) else { return date }
    formatter.locale = locale
    formatter.setLocalizedDateFormatFromTemplate(short ? "dMMM" : "EEEEdMMMMy")
    return formatter.string(from: day)
  }
}
