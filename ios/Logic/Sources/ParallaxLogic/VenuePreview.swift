import Foundation

/// The publisher's chosen preview, never a stock image or an arbitrary image on the page.
public struct VenuePreview: Sendable, Hashable {
  public let name: String
  public let page: URL
  private let discovery: Bool

  public init?(links: [URL], allowLookup: Bool, workTitle: String? = nil) {
    discovery = false
    guard allowLookup else { return nil }
    let places = AnswerVenue.requests(in: links, allowLookup: true).map(\.name)
      + AnswerPlace.pins(in: links).map(\.name)
    guard places.count == 1, let name = places.first else { return nil }
    let sites = links.filter {
      AnswerMedia.canEmbed($0) && $0.host?.lowercased() != "maps.apple.com"
        && $0.query == nil && $0.absoluteString.utf8.count <= 1024
        && !["pdf", "zip", "ics"].contains($0.pathExtension.lowercased())
    }
    // A theatre is the map pin, while the publisher may be the production.
    // Only an explicit title with an exact domain label or path segment qualifies.
    if let workTitle, (4...100).contains(Self.key(workTitle).count),
      let publisher = sites.first(where: { site in
        let labels = (site.host ?? "").split(separator: ".").dropLast().map(String.init)
        return (labels + site.pathComponents).contains { Self.key($0) == Self.key(workTitle) }
      }) {
      self.name = workTitle
      self.page = publisher
      return
    }
    guard let page = sites.first(where: { Self.identifies(name, in: $0) }) ?? sites.first else {
      return nil
    }
    self.name = name
    self.page = page
  }

  /// A checked public discovery can use its publisher's own share image.
  public init?(topic: String, publisher: URL) {
    let name = topic.trimmingCharacters(in: .whitespacesAndNewlines)
    guard Self.key(name).count >= 3, AnswerMedia.canEmbed(publisher),
      publisher.query == nil, publisher.fragment == nil,
      publisher.absoluteString.utf8.count <= 1024 else { return nil }
    self.name = name
    self.page = publisher
    discovery = true
  }

  private static func key(_ value: String) -> String {
    value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
      .filter { $0.isLetter || $0.isNumber }
  }

  private static func identifies(_ name: String, in url: URL) -> Bool {
    let needle = key(name)
    guard needle.count >= 3 else { return false }
    return key(url.host ?? "").contains(needle) || key(url.path).contains(needle)
  }

  public func image(in data: Data, from url: URL) -> AnswerMedia? {
    guard AnswerMedia.canEmbed(url) else { return nil }
    let html = String(decoding: data.prefix(262144), as: UTF8.self)
    let head = html[..<(html.range(of: "</head", options: .caseInsensitive)?.lowerBound ?? html.endIndex)]
    var matchesVenue = Self.identifies(name, in: url)
    // A festival's own site can use a shorter official name than its full listing.
    let brand = Self.key(name).replacingOccurrences(
      of: #"(?:international)?(?:film)?festival$"#, with: "", options: .regularExpression)
    let labels = (url.host ?? "").split(separator: ".").dropLast().map { Self.key(String($0)) }
    if discovery, brand.count >= 5, labels.contains(brand) { matchesVenue = true }
    var imageURL: URL?
    for match in head.matches(of: /<meta\s+[^<>]{1,4096}>/.ignoresCase()).prefix(200) {
      var fields: [String: String] = [:]
      for attr in match.0.matches(of: /\s(property|name|content)\s*=\s*(?:"([^"]*)"|'([^']*)')/.ignoresCase()) {
        fields[attr.1.lowercased()] = String(attr.2 ?? attr.3 ?? "")
          .replacingOccurrences(of: "&amp;", with: "&")
          .replacingOccurrences(of: "&#39;", with: "'")
      }
      let field = (fields["property"] ?? fields["name"])?.lowercased() ?? ""
      guard let value = fields["content"] else { continue }
      if ["og:title", "twitter:title", "og:site_name"].contains(field) {
        let key = Self.key(name)
        if key.count >= 3 && Self.key(value).contains(key) { matchesVenue = true }
      }
      guard imageURL == nil, ["og:image", "og:image:url", "twitter:image"].contains(field),
        !value.isEmpty, value.utf8.count <= 2048,
        let image = URL(string: value, relativeTo: url)?.absoluteURL,
        AnswerMedia.canEmbed(image), !["svg", "ico"].contains(image.pathExtension.lowercased()),
        !["logo", "favicon", "placeholder", "sprite"].contains(where: image.path.lowercased().contains)
      else { continue }
      imageURL = image
    }
    // Some publishers omit social metadata. Require both a matching site and
    // the subject's name in an actual photo filename. Ignore unrelated hero art.
    if discovery, matchesVenue, imageURL == nil, brand.count >= 5 {
      let subject = Self.key(name)
      for match in html.matches(of: /<img\s+[^<>]{0,4096}?\bsrc\s*=\s*(?:"([^"]+)"|'([^']+)')/.ignoresCase()).prefix(60) {
        let path = String(match.1 ?? match.2 ?? "").replacingOccurrences(of: "&amp;", with: "&")
        guard path.utf8.count <= 2048, let image = URL(string: path, relativeTo: url)?.absoluteURL,
          AnswerMedia.canEmbed(image), ["jpg", "jpeg", "png", "webp"].contains(image.pathExtension.lowercased())
        else { continue }
        let file = Self.key(image.deletingPathExtension().lastPathComponent)
        guard (file.contains(subject) || (file.contains(brand) && file.contains("festival"))),
          !["avatar", "icon", "logo", "placeholder", "sprite"].contains(where: file.contains)
        else { continue }
        imageURL = image
        break
      }
    }
    guard matchesVenue, let imageURL else { return nil }
    return AnswerMedia(url: imageURL, caption: name + " · " + (url.host ?? ""), kind: .image)
  }
}

extension VenuePreview {
  /// For a verified restaurant menu, look beyond the site's generic share image.
  public func menuPhotos(in data: Data) -> [AnswerMedia] {
    guard let original = image(in: data, from: page) else { return [] }
    let html = String(decoding: data.prefix(4 * 1024 * 1024), as: UTF8.self)
    var photos: [AnswerMedia] = []
    var seen = Set<URL>()
    for tag in html.matches(of: /<img\s+[^<>]{1,4096}>/.ignoresCase()).prefix(100) {
      var values: [String: String] = [:]
      for field in tag.0.matches(of: /\s(src|alt)\s*=\s*["']([^"']+)["']/.ignoresCase()) {
        values[field.1.lowercased()] = String(field.2).replacingOccurrences(of: "&amp;", with: "&")
      }
      guard let caption = values["alt"], (5...145).contains(caption.count),
        let src = values["src"], let url = URL(string: src, relativeTo: page)?.absoluteURL,
        AnswerMedia.canEmbed(url), url.query == nil, url.fragment == nil,
        ["jpg", "jpeg", "webp", "png"].contains(url.pathExtension.lowercased()),
        !["logo","banner","icon","avatar","placeholder","tracking"].contains(where: url.path.lowercased().contains),
        let host = url.host?.lowercased(),
        (host == page.host || host.split(separator: ".").contains(where: { Self.key(String($0)) == Self.key(name) })),
        caption.lowercased().split(whereSeparator: { !$0.isLetter }).contains(where: {
          $0.count > 3 && url.path.lowercased().contains($0)
        }), seen.insert(url).inserted else { continue }
      photos.append(AnswerMedia(url: url, caption: caption + " · " + name, kind: .image))
      if photos.count == 5 { break }
    }
    return photos.isEmpty ? [original] : photos
  }
}
