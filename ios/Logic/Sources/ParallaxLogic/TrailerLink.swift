import Foundation

/// Pass just a validated video ID to the embedded player. External trailer pages
/// remain links, never arbitrary web views inside the article.
public struct TrailerLink: Equatable, Sendable {
  public let id: String
  public let url: URL

  public init?(_ raw: String?) {
    guard let raw, let link = URL(string: raw), AnswerMedia.canEmbed(link),
      let parts = URLComponents(url: link, resolvingAgainstBaseURL: false)
    else { return nil }
    let value: String
    switch parts.host?.lowercased() {
    case "youtu.be":
      value = String(parts.path.dropFirst())
    case "www.youtube.com", "youtube.com", "m.youtube.com":
      if parts.path == "/watch" {
        let ids = (parts.queryItems ?? []).filter { $0.name == "v" }
        guard ids.count == 1, let key = ids.first?.value else { return nil }
        value = key
      } else if parts.path.hasPrefix("/embed/") {
        value = String(parts.path.dropFirst(7))
      } else { return nil }
    default: return nil
    }
    guard value.utf8.count == 11,
      value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
      let direct = URL(string: "https://www.youtube.com/watch?v=" + value)
    else { return nil }
    id = value
    url = direct
  }
}
