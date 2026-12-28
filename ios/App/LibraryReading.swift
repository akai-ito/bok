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

  var attachmentLabel: String {
    guard kind == "message", !body.isEmpty else { return displayTitle }
    let excerpt = body.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(96)
    return displayTitle + " · " + excerpt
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
      SelectablePassage(AttributedString(quote.line), style: .title3)
    } else if formatted {
      Text(LibraryMarkdown.inline(title)).tint(Ink.Data.water)
    } else {
      Text(verbatim: title)
    }
  }

  @MainActor @ViewBuilder var readingBody: some View {
    if kind == "mail" {
      if let blocks = meta?.mailBlocks, !blocks.isEmpty {
        MailBody(blocks: blocks)
      } else {
        MailText(content: mailText)
      }
    } else if formatted {
      LibraryReading(quote?.details ?? body)
    } else {
      SelectablePassage(AttributedString(body))
    }
  }
}

struct MailBlock: Decodable, Sendable {
  struct Run: Decodable, Sendable {
    let text, link: String?
  }
  let runs: [Run]?
  let quoted, heading: Bool?
  let image: Data?
  let alt, link: String?
}

/// No web view, remote resources or sender-defined styling. Label links with their destination.
private struct MailBody: View {
  let blocks: [MailBlock]

  var body: some View {
    LazyVStack(alignment: .leading, spacing: Measure.inset) {
      ForEach(blocks.indices, id: \.self) { index in
        let block = blocks[index]
        if let image = block.image, let picture = UIImage(data: image) {
          Image(uiImage: picture).resizable().scaledToFit()
            .frame(maxWidth: picture.size.width, alignment: .leading)
            .clipShape(.rect(cornerRadius: Measure.gap)).accessibilityLabel(block.alt ?? "")
          if let link = block.link, let url = URL(string: link), AnswerMedia.webLink(url) {
            Link(url.host ?? link, destination: url).font(TypeStyle.detail)
          }
        } else if let runs = block.runs {
          let quote = block.quoted == true
          SelectablePassage(paragraph(runs), style: block.heading == true ? .headline : .body,
                            color: quote ? Ink.secondary : Ink.passage)
            .padding(.leading, quote ? Measure.inset : 0)
            .overlay(alignment: .leading) {
              if quote { Capsule().fill(Ink.secondary).frame(width: 2) }
            }
        }
      }
    }.tint(Ink.Data.water)
  }

  private func paragraph(_ runs: [MailBlock.Run]) -> AttributedString {
    var result = AttributedString()
    for (index, run) in runs.enumerated() {
      let text = run.text ?? ""
      if let link = run.link, let url = URL(string: link), AnswerMedia.webLink(url) {
        var label = AttributedString(text == link ? (url.host ?? text) : text)
        label.link = url
        result.append(label)
        if let host = url.host, text != link, text != host,
           index + 1 == runs.count || runs[index + 1].link != link {
          var destination = AttributedString(" ↗ " + host)
          destination.font = TypeStyle.caption
          destination.link = url
          result.append(destination)
        }
      } else {
        result.append(MailText.linked(text))
      }
    }
    return result
  }
}

/// Show the actual destination. Mail is plain text, never executable HTML.
struct MailText: View {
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
        SelectablePassage(Self.linked(part), color: part.hasPrefix(">") ? Ink.secondary : Ink.primary)
      }
    }
  }

  private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
  static func linked(_ text: String) -> AttributedString {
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
