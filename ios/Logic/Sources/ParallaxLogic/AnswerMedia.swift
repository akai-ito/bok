import Foundation

public struct AnswerMedia: Hashable, Sendable, Identifiable {
  public enum Kind: Sendable { case image, video, watch }
  public let url: URL
  public let caption: String
  public let kind: Kind
  public var id: URL { url }

  public static func webLink(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
      let host = url.host, !host.isEmpty, url.user == nil, url.password == nil
    else { return false }
    return true
  }

  // Do not treat a device address or a non-web URL as an embedded resource.
  public static func canEmbed(_ url: URL) -> Bool {
    guard webLink(url), url.scheme?.lowercased() == "https", url.port == nil || url.port == 443,
      let host = url.host?.lowercased(), host.utf8.count < 254,
      host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) })
    else { return false }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count > 1, let suffix = labels.last, suffix.first?.isLetter == true,
      !["local", "localhost", "internal", "lan", "home", "arpa", "onion"].contains(String(suffix)),
      !host.hasSuffix(".ts.net")
    else { return false }
    return labels.allSatisfy { !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-" }
  }

  public static func split(_ rich: AttributedString) -> (
    text: AttributedString, items: [AnswerMedia]
  ) {
    var text = AttributedString()
    var items: [AnswerMedia] = []
    for run in rich.runs {
      let part = rich[run.range]
      if run.imageURL == nil, run.link?.scheme == "bok-item" {
        // ReplyText only activates IDs that were actually returned during this turn.
        text.append(AttributedString(part))
        continue
      }
      let candidate = run.imageURL ?? run.link
      guard let url = candidate, webLink(url) else {
        var safe = AttributedString(part)
        safe.link = nil
        safe.imageURL = nil
        text.append(safe)
        continue
      }
      let kind: Kind
      if canEmbed(url), run.imageURL != nil {
        kind = .image
      } else if canEmbed(url), ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()) {
        kind = .video
      } else if canEmbed(url), let host = url.host?.lowercased(),
        (["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host)
          && (url.path == "/watch" || url.path.hasPrefix("/shorts/")))
          || (["youtu.be", "vimeo.com", "www.vimeo.com"].contains(host) && url.path.count > 1)
      {
        kind = .watch
      } else {
        var link = AttributedString(part)
        link.imageURL = nil
        link.link = url
        text.append(link)
        continue
      }
      let caption = String(part.characters).trimmingCharacters(in: .whitespacesAndNewlines)
      if !items.contains(where: { $0.url == url }) {
        items.append(
          AnswerMedia(url: url, caption: caption.isEmpty ? url.host ?? "" : caption, kind: kind))
      }
    }
    return (text, items)
  }
}
