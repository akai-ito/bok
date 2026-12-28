import ParallaxLogic
import SwiftUI

/// Saved assistant text and notebook pages share chat typography, including code and tables.
struct LibraryReading: View {
  let bodyText: String
  init(_ text: String) { bodyText = text }

  var body: some View {
    ReplyText(text: bodyText, streaming: false, citations: [], loadPhotos: false) { code in
      UIPasteboard.general.string = code
    }.id(bodyText)
  }
}

extension Item {
  private var formatted: Bool { kind == "saved" || kind == "discovery" || kind == "chat" }

  // A quote's saved title is a shortened copy of its first line. Show it just once.
  private var quote: (line: String, details: String)? {
    guard kind == "saved", meta?.from == "Daily quote", body.hasPrefix(title),
      let breakAt = body.firstIndex(where: \.isNewline)
    else { return nil }
    return (String(body[..<breakAt]), String(body[breakAt...].drop(while: \.isWhitespace)))
  }

  var displayTitle: String { formatted ? LibraryMarkdown.preview(title) : title }

  private var mailText: String {
    let content = body.replacingOccurrences(of: "\r\n", with: "\n")
    guard let sender = meta?.sender, !sender.isEmpty, content.hasPrefix(sender + "\n\n")
      else { return content }
    return String(content.dropFirst(sender.count + 2))
  }

  var displayPreview: String {
    if kind == "mail" {
      return String(mailText.prefix(600)).split(whereSeparator: \.isWhitespace)
        .joined(separator: " ").prefix(190).description
    }
    if formatted { return String(LibraryMarkdown.preview(quote?.details ?? body).prefix(190)) }
    return String(body.prefix(190)).replacingOccurrences(of: "\n", with: " ")
  }

  @ViewBuilder var readingTitle: some View {
    if let quote {
      Text(verbatim: quote.line).textSelection(.enabled)
    } else if formatted {
      Text(LibraryMarkdown.inline(title)).tint(Ink.Data.water)
    } else {
      Text(verbatim: title)
    }
  }

  @ViewBuilder var readingBody: some View {
    if kind == "mail" {
      MailText(content: mailText)
    } else if formatted {
      LibraryReading(quote?.details ?? body)
    } else {
      Text(verbatim: body).lineSpacing(4).textSelection(.enabled)
    }
  }
}

/// Show the actual destination. Mail is plain text, never executable HTML.
private struct MailText: View {
  let content: String
  private var paragraphs: [String] {
    content.components(separatedBy: "\n\n")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  var body: some View {
    let parts = paragraphs
    LazyVStack(alignment: .leading, spacing: Measure.inset) {
      ForEach(parts.indices, id: \.self) { index in
        let part = parts[index]
        Text(linked(part)).font(TypeStyle.body).lineSpacing(4).textSelection(.enabled)
          .foregroundStyle(part.hasPrefix(">") ? Ink.secondary : Ink.primary)
          .tint(Ink.Data.water)
      }
    }
  }

  private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
  private func linked(_ text: String) -> AttributedString {
    let value = NSMutableAttributedString(string: text)
    let bounds = NSRange(location: 0, length: value.length)
    for match in Self.detector?.matches(in: text, range: bounds) ?? [] {
      if let url = match.url, AnswerMedia.webLink(url) {
        value.addAttribute(.link, value: url, range: match.range)
      }
    }
    return AttributedString(value)
  }
}
