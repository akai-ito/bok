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
  }
  let id: Int
  let style: Style
  let text: AttributedString
  let gap: CGFloat
}

private actor ReplyLayout {
  private var consumed = 0
  private var completed: [ReplyLine] = []
  private var partial = ""
  private var fence: String?
  private var language = ""
  private var code = ""
  private var paragraph = false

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
      if partial.hasPrefix("```") || partial.hasPrefix("~~~") { return completed }
      let previous = paragraph
      let n = completed.count
      consume(partial)
      let preview = completed
      if completed.count != n { completed.removeLast() }
      paragraph = previous
      fence = nil
      return preview
    }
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

  private func consume(_ source: String) {
    let body = source.trimmingCharacters(in: .whitespaces)
    if let fence {
      if body.hasPrefix(fence) { closeCode() } else { code += source + "\n" }
      return
    }
    if body.hasPrefix("```") || body.hasPrefix("~~~") {
      fence = String(body.prefix(3))
      language = String(body.dropFirst(3).prefix(32)).trimmingCharacters(in: .whitespaces)
      return
    }
    guard !body.isEmpty else {
      paragraph = true
      return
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
    let raw = String(content)
    let rich =
      (try? AttributedString(
        markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(raw)
    completed.append(block(style, rich))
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
          withAnimation(.easeOut(duration: 0.20)) { settled = Double(new) }
        } else {
          settled = Double(new)
        }
      }
  }
}

struct ReplyText: View {
  let text: String
  let streaming: Bool
  let copy: (String) -> Void
  @State private var layout = ReplyLayout()
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var lines: [ReplyLine] = []

  private struct Progress: Equatable {
    let bytes: Int
    let finished: Bool
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(lines) { line in
        render(line).padding(.top, line.gap).transition(.opacity)
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .task(id: Progress(bytes: text.utf8.count, finished: !streaming)) {
        guard !Task.isCancelled else { return }
        let updated = await layout.render(text, finished: !streaming)
        if !Task.isCancelled {
          if streaming && !reduce && updated.count > lines.count {
            withAnimation(.easeOut(duration: 0.13)) { lines = updated }
          } else {
            lines = updated
          }
        }
      }
  }

  @ViewBuilder private func render(_ line: ReplyLine) -> some View {
    let tail = streaming && !reduce && line.id == lines.last?.id
    let text = Text(line.text).lineSpacing(5)
      .modifier(ArrivingText(length: tail ? line.text.characters.count : 0, active: tail))
      .textSelection(.enabled)
    switch line.style {
    case .body: text
    case .heading(let level):
      text.font(level == 1 ? .title3.bold() : .headline).accessibilityAddTraits(.isHeader)
    case .item(let marker, let depth):
      HStack(alignment: .firstTextBaseline, spacing: 9) {
        Text(marker).foregroundStyle(Ink.secondary).monospacedDigit()
        text
      }.padding(.leading, CGFloat(depth * 14 + 3))
    case .quote:
      text.foregroundStyle(.secondary).padding(.leading, 13)
        .overlay(alignment: .leading) { Capsule().fill(Ink.secondary).frame(width: 3) }
    case .code(let language):
      VStack(spacing: 0) {
        HStack {
          Text(language.isEmpty ? "Code" : language).font(.footnote.weight(.medium)).lineLimit(1)
          Spacer()
          Button {
            copy(String(line.text.characters))
          } label: {
            Image(systemName: "square.on.square").glyph(15).frame(width: 44, height: 44)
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
