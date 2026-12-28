import ParallaxLogic
import SwiftUI

// A turn is append-only until completion. Keep formatted lines and unfinished fences off
// the main actor. Only the unfinished line changes between newline boundaries.
private struct ReplyLine: Sendable, Identifiable {
  enum Style: Sendable {
    case body
    case heading(Int)
    case item(String, Int)
    case quote
    case code(String)
    case table(ReplyTable)
    case media([AnswerMedia])
    case weather(String)
  }
  let id: Int
  let style: Style
  let text: AttributedString
  let gap: CGFloat
  var thumbnail: AnswerMedia?
  var upload: String?
  var preview: VenuePreview?
  var credit: AttributedString?

  var hasPhotos: Bool {
    if case .media(let items) = style { return items.contains { $0.kind == .image } }
    return thumbnail != nil
  }
}

private actor ReplyLayout {
  private var consumed = 0
  private var completed: [ReplyLine] = []
  private var partial = ""
  private var fence: String?
  private var language = ""
  private var code = ""
  private var paragraph = false
  private var possibleHeader: String?

  func render(_ answer: String, finished: Bool) -> [ReplyLine] {
    let size = answer.utf8.count
    guard size >= consumed else { return completed }
    let added = String(decoding: answer.utf8.dropFirst(consumed), as: UTF8.self)
    consumed = size
    let lines = added.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    for line in lines.dropLast() {
      consume(partial + line)
      partial = ""
    }
    if let last = lines.last { partial += last }
    if finished {
      if !partial.isEmpty { consume(partial) }
      partial = ""
      if fence != nil { closeCode() }
    }
    if fence != nil {
      return completed + [block(.code(language), AttributedString(code + partial))]
    }
    if !partial.isEmpty {
      // Give a partial heading/list its final indentation immediately. Committing it
      // would duplicate the row when the next chunk completes the line.
      if partial.contains("![") { return completed }
      if partial.hasPrefix("```") || partial.hasPrefix("~~~") { return completed }
      // Wait for the entire row to avoid flashing its Markdown punctuation.
      if !paragraph, let last = completed.last, case .table = last.style,
        partial.count <= 32 || partial.contains("|")
      {
        return completed
      }
      if possibleHeader != nil, partial.allSatisfy({ "|:- ".contains($0) }) {
        return Array(completed.dropLast())
      }
      if partial.contains("|"), partial.count < 256 { return completed }
      let previous = paragraph
      let n = completed.count
      consume(partial, previewing: true)
      let preview = completed
      if completed.count != n { completed.removeLast() }
      paragraph = previous
      fence = nil
      return preview
    }
    if !finished, possibleHeader != nil { return Array(completed.dropLast()) }
    return completed
  }

  private func block(_ style: ReplyLine.Style, _ text: AttributedString) -> ReplyLine {
    ReplyLine(
      id: completed.count, style: style, text: text,
      gap: completed.isEmpty ? 0 : (paragraph ? 13 : 5))
  }

  private func closeCode() {
    if code.last == "\n" { code.removeLast() }
    completed.append(block(.code(language), AttributedString(code)))
    code = ""
    fence = nil
    paragraph = true
  }

  private func consume(_ source: String, previewing: Bool = false) {
    let header = possibleHeader
    if !previewing { possibleHeader = nil }
    let body = source.trimmingCharacters(in: .whitespaces)
    if let fence {
      if body.hasPrefix(fence) { closeCode() } else { code += source + "\n" }
      return
    }
    if body.hasPrefix("```") || body.hasPrefix("~~~") {
      let marker = body.prefix { $0 == body.first }
      fence = String(marker)
      language = String(body.dropFirst(marker.count).prefix(32)).trimmingCharacters(in: .whitespaces)
      return
    }
    guard !body.isEmpty else {
      paragraph = true
      return
    }
    if !previewing, !paragraph, body.contains("|"), let last = completed.last {
      if let header, let table = ReplyTable(header: header, divider: body) {
        completed[last.id] = ReplyLine(
          id: last.id, style: .table(table), text: AttributedString(""), gap: last.gap)
        return
      }
      if case .table(var table) = last.style, table.append(body) {
        completed[last.id] = ReplyLine(
          id: last.id, style: .table(table), text: last.text, gap: last.gap)
        return
      }
    }
    var style = ReplyLine.Style.body
    var content = body[...]
    let hashes = body.prefix { $0 == "#" }.count
    let digits = body.prefix { $0.isNumber }.count
    let depth = min(4, source.prefix(while: \.isWhitespace).count / 2)
    if (1...6).contains(hashes), body.dropFirst(hashes).first == " " {
      style = .heading(hashes)
      content = body.dropFirst(hashes + 1)
      paragraph = true
    } else if body.hasPrefix("> ") {
      style = .quote
      content = body.dropFirst(2)
    } else if ["- ", "* ", "+ ", "• "].contains(String(body.prefix(2))) {
      style = .item("•", depth)
      content = body.dropFirst(2)
    } else if (1...9).contains(digits),
      body.dropFirst(digits).hasPrefix(". ") || body.dropFirst(digits).hasPrefix(") ")
    {
      style = .item(String(body.prefix(digits + 1)), depth)
      content = body.dropFirst(digits + 2)
    }
    if !previewing, case .body = style, body.contains("|") { possibleHeader = body }
    var raw = String(content)
    if let weather = AnswerWeather(raw) {
      raw = weather.summary
      style = .weather(weather.icon)
    }
    let rich =
      (try? AttributedString(
        markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(raw)
    let parts = AnswerMedia.split(rich)
    let label = String(parts.text.characters).trimmingCharacters(in: .whitespaces)
    let credit = label.range(
      of: #"^(?:[\p{L}\d'’-]+ ){0,3}(?:photo|image)s? (?:by|via|credits?)\b"#,
      options: [.caseInsensitive, .regularExpression]) != nil
    if credit && parts.items.isEmpty, let last = completed.last, last.hasPhotos, last.credit == nil {
      if !previewing {
        completed[last.id].credit = parts.text
        paragraph = true
      }
      return
    }
    if !previewing && !parts.items.isEmpty {
      possibleHeader = nil
      if parts.items.count == 1, let item = parts.items.first, item.kind == .image,
        !label.isEmpty, !credit
      {
        var line = block(style, parts.text)
        line.thumbnail = item
        completed.append(line)
        paragraph = true
        return
      }
      if let last = completed.last, last.credit == nil, case .media(let prior) = last.style {
        let added = parts.items.filter { !prior.map(\.url).contains($0.url) }
        completed[last.id] = ReplyLine(
          id: last.id, style: .media(prior + added), text: last.text, gap: last.gap)
      } else {
        completed.append(block(.media(parts.items), AttributedString("")))
      }
      paragraph = true
      if credit, let last = completed.last, last.hasPhotos {
        completed[last.id].credit = parts.text
        return
      }
    }
    guard !label.isEmpty else { return }
    var line = block(style, parts.text)
    let references = Set(rich.runs.compactMap(\.link).filter { $0.scheme == "bok-upload" })
    if references.count == 1 { line.upload = references.first?.absoluteString }
    if !previewing, references.isEmpty, parts.items.isEmpty, case .item = style,
      completed.lazy.compactMap(\.preview).prefix(6).count < 6 {
      let titles = parts.text.runs.compactMap { run -> String? in
        guard run.link == nil, run.inlinePresentationIntent?.contains(.emphasized) == true else { return nil }
        return String(parts.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
      }
      line.preview = VenuePreview(links: parts.text.runs.compactMap(\.link), allowLookup: true,
                                  workTitle: titles.count == 1 ? titles.first : nil)
    }
    completed.append(line)
    paragraph = false
  }
}

// The network sets the pace. Soften just the newest glyphs, without staging a
// second copy of the text or delaying selection, copy and assistive reading.
private struct InkArrival: TextRenderer {
  let count: Double
  var animatableData: Double

  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    var pending = min(24.0, max(0.0, count - animatableData))
    for line in layout.reversed() {
      if pending <= 0.01 {
        context.draw(line)
        continue
      }
      for run in line.reversed() {
        if pending <= 0.01 {
          context.draw(run)
          continue
        }
        let cut = max(0, run.count - Int(ceil(pending)))
        if cut > 0 { context.draw(run[0..<cut]) }
        for i in (cut..<run.count).reversed() {
          var next = context
          next.opacity = max(0.34, 1 - pending * 0.09)
          next.draw(run[i])
          pending -= 1
        }
      }
    }
  }
}

private struct ArrivingText: ViewModifier {
  let length: Int
  let active: Bool
  @State private var settled: Double = 0
  func body(content: Content) -> some View {
    let size = Double(length)
    content.textRenderer(InkArrival(count: size, animatableData: active ? settled : size))
      .onChange(of: length, initial: true) { old, new in
        if active && new > old {
          withAnimation(Rhythm.arrival) { settled = Double(new) }
        } else {
          settled = Double(new)
        }
      }
  }
}

struct ReplyText: View {
  let text: String
  let streaming: Bool
  let citations: [WebLink]
  let loadPhotos: Bool
  var originals: [Item] = []
  var uploadPhotos: [String: InputDocument.Selection] = [:]
  @State private var selectedOriginal: Item?
  let copy: (String) -> Void
  @State private var layout = ReplyLayout()
  @Environment(\.reducedMotion) private var reduce
  @State private var lines: [ReplyLine] = []
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var cards = PlaceCards()
  @State private var pins: [AnswerPlace] = []
  @State private var venues: [AnswerVenue] = []

  private struct Progress: Equatable {
    let bytes: Int
    let finished: Bool
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(lines) { line in
        row(line).padding(.top, line.gap).transition(.opacity)
      }
      if !pins.isEmpty || (loadPhotos && !venues.isEmpty) {
        ReplyMap(pins: pins, venues: loadPhotos ? venues : [], loadPreview: loadPhotos, cards: cards)
          .padding(.vertical, Measure.content)
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .environment(\.openURL, OpenURLAction { url in
        if let match = original(url) {
          selectedOriginal = match
          return .handled
        }
        if cards.open(url) { return .handled }
        return AnswerMedia.webLink(url) ? .systemAction : .discarded
      })
      .modifier(PlaceCardPresenter(cards: cards))
      .sheet(item: $selectedOriginal) { match in
        NavigationStack {
          ActivitySource(match: match, showing: Binding(
            get: { selectedOriginal != nil }, set: { if !$0 { selectedOriginal = nil } }))
            .toolbar {
              ToolbarItem(placement: .confirmationAction) { Button("Done") { selectedOriginal = nil } }
            }
        }
      }
      .task(id: Progress(bytes: text.utf8.count, finished: !streaming)) {
        guard !Task.isCancelled else { return }
        let updated = await layout.render(text, finished: !streaming)
        if !Task.isCancelled {
          if !streaming {
            let links = updated.flatMap { line -> [URL] in
              if case .table(let table) = line.style {
                return ([table.headings] + table.rows).flatMap { row in
                  row.flatMap { $0.runs.compactMap(\.link) }
                }
              }
              let links = line.text.runs.compactMap(\.link)
              if loadPhotos { cards.associate(links) }
              return links
            }
            pins = AnswerPlace.pins(in: links)
            venues = AnswerVenue.requests(in: links, allowLookup: loadPhotos)
          }
          if streaming && !reduce && updated.count > lines.count {
            withAnimation(Rhythm.line) { lines = updated }
          } else {
            lines = updated
          }
        }
      }
  }

  private func original(_ url: URL) -> Item? {
    guard url.scheme == "bok-item" else { return nil }
    return originals.first { ["message", "memory"].contains($0.kind) && url.absoluteString == "bok-item:" + $0.id }
  }

  private var numbers: [URL: Int] {
    var links = [URL: Int]()
    for (i, source) in citations.enumerated() {
      if let url = source.destination { links[url] = i + 1 }
    }
    return links
  }

  private func linked(_ input: AttributedString) -> AttributedString {
    guard input.runs.contains(where: { $0.link != nil }) else { return input }
    let references = numbers
    var result = AttributedString()
    var previous: URL?
    func mark() {
      if let previous, let n = references[previous] {
        var badge = AttributedString("\u{202F}[\(n)]")
        badge.font = TypeStyle.caption.bold()
        badge.link = previous
        badge.foregroundColor = Ink.Data.water
        result.append(badge)
      }
    }
    for run in input.runs {
      if previous != run.link { mark() }
      var part = AttributedString(input[run.range])
      previous = run.link
      if let url = run.link {
        if AnswerMedia.webLink(url) || original(url) != nil { part.underlineStyle = .single } else { part.link = nil }
      }
      result.append(part)
    }
    mark()
    return result
  }

  @ViewBuilder private func row(_ line: ReplyLine) -> some View {
    let upload = line.upload.flatMap { uploadPhotos[$0] }
    if upload != nil || line.thumbnail != nil || (loadPhotos && line.preview != nil) {
      let layout = typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: Measure.inset))
        : AnyLayout(HStackLayout(alignment: .top, spacing: Measure.inset))
      layout {
        if let upload {
          InputDocument(file: upload.file, group: upload.group, tile: CGSize(width: 82, height: 98))
            .id(line.upload)
        } else if let thumbnail = line.thumbnail {
          ReplyGallery(
            items: [thumbnail], citations: numbers, loadPhotos: loadPhotos,
            thumbnail: true, credit: line.credit.map(linked))
        } else if let preview = line.preview {
          VenuePhoto(request: preview).id(preview)
        }
        render(line).fixedSize(horizontal: false, vertical: true)
      }
      .padding(.vertical, Measure.tight)
    } else {
      render(line)
    }
  }

  @ViewBuilder private func passage(_ line: ReplyLine) -> some View {
    let rich = linked(line.text)
    if streaming && !reduce && line.id == lines.last?.id {
      Text(rich).lineSpacing(5).tint(Ink.Data.water)
        .modifier(ArrivingText(length: line.text.characters.count, active: true))
        .textSelection(.enabled)
    } else {
      switch line.style {
      case .weather: SelectablePassage(rich, style: .callout, spacing: 5)
      case .heading(let level):
        SelectablePassage(rich, style: level == 1 ? .title3 : .headline, spacing: 5, bold: true)
      case .quote: SelectablePassage(rich, color: Ink.secondary, spacing: 5)
      case .code: SelectablePassage(rich, style: .callout, spacing: 5, monospaced: true)
      default: SelectablePassage(rich, spacing: 5)
      }
    }
  }

  @ViewBuilder private func render(_ line: ReplyLine) -> some View {
    let text = passage(line)
    switch line.style {
    case .body: text
    case .weather(let icon):
      HStack(alignment: .center, spacing: Measure.inset) {
        Image(systemName: icon).symbolRenderingMode(.multicolor)
          .font(.title).foregroundStyle(Ink.Figure.gold)
        text.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(Measure.content)
      .background(Ink.Data.water.opacity(0.13), in: .rect(cornerRadius: Measure.cardRadius))
      .padding(.vertical, Measure.tight)
    case .heading(let level):
      text.font(level == 1 ? .title3.bold() : .headline).accessibilityAddTraits(.isHeader)
    case .item("•", _) where line.upload != nil || line.thumbnail != nil || (line.preview != nil && loadPhotos):
      text
    case .item(let marker, let depth):
      HStack(alignment: .top, spacing: 9) {
        Text(marker).foregroundStyle(Ink.secondary).monospacedDigit()
        text
      }.padding(.leading, CGFloat(depth * 14 + 3))
    case .quote:
      text.foregroundStyle(.secondary).padding(.leading, 13)
        .overlay(alignment: .leading) { Capsule().fill(Ink.secondary).frame(width: 3) }
    case .media(let items):
      ReplyGallery(
        items: items, citations: numbers, loadPhotos: loadPhotos, credit: line.credit.map(linked))
    case .table(let table):
      AnswerTable(table: table, format: linked).tint(Ink.Data.water)
    case .code("email"):
      VStack(alignment: .leading, spacing: Measure.inset) {
        Label("Original email", systemImage: "envelope").font(TypeStyle.caption)
          .foregroundStyle(Ink.secondary)
        SelectablePassage(line.text)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(.leading, Measure.content)
      .overlay(alignment: .leading) { Capsule().fill(Ink.Data.water.opacity(0.50)).frame(width: 3) }
      .padding(.vertical, Measure.inset)
    case .code(let language):
      VStack(spacing: 0) {
        HStack {
          Text(language.isEmpty ? "Code" : language).font(.footnote.weight(.medium)).lineLimit(1)
          Spacer()
          Button {
            copy(String(line.text.characters))
          } label: {
            Image(systemName: "square.on.square").glyph(15).frame(
              width: Measure.hit, height: Measure.hit)
          }.accessibilityLabel("Copy code")
        }.foregroundStyle(Ink.secondary).padding(.leading, 15).padding(.trailing, 4)
        ScrollView(.horizontal) {
          text.font(.system(.callout, design: .monospaced))
            .fixedSize().padding(.horizontal, 15).padding(.bottom, 16)
        }
      }.tile()
    }
  }
}
