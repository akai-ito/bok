import Foundation

public enum LibraryMarkdown {
  /// Inline labels must never open local files, app schemes or credentialed URLs.
  public static func inline(_ source: String) -> AttributedString {
    let value = (try? AttributedString(
      markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(source)
    var result = AttributedString()
    for run in value.runs {
      var part = AttributedString(value[run.range])
      part.imageURL = nil
      part.link = (run.link ?? run.imageURL).flatMap { AnswerMedia.webLink($0) ? $0 : nil }
      result.append(part)
    }
    return result
  }

  /// A row has one action. Keep a link's label without nesting a link inside its button.
  public static func preview(_ source: String, matching query: String = "") -> String {
    let sample = String(source.prefix(1200))
      .replacingOccurrences(of: #"(?m)^\s*(?:#{1,6}|[-*+>])\s+"#, with: "", options: .regularExpression)
      .replacingOccurrences(of: #"\[([^\]\n]+)\]\([^\)\n]*$"#, with: "$1", options: .regularExpression)
    let text = String(inline(sample).characters).split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
    guard !query.isEmpty, let hit = text.range(of: query, options: .caseInsensitive),
      let start = text.index(hit.lowerBound, offsetBy: -24, limitedBy: text.startIndex),
      start > text.startIndex
    else { return text }
    return "…" + text[start...]
  }
}
