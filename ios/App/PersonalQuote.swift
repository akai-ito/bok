import CryptoKit
import SwiftUI
import WidgetKit
import ParallaxLogic

fileprivate struct Reading: Codable, Equatable {
  let day, text, author, source, reason: String

  var line: String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("“") || trimmed.hasPrefix("\"") { return trimmed }
    return "“" + trimmed + "”"
  }

  var title: String { String(line.unicodeScalars.prefix(150)) }

  var bookmark: [String: String] {
    let body = [line, "— " + author, source, reason].filter { !$0.isEmpty }
      .joined(separator: "\n\n")
    return [
      "title": title,
      "body": body, "source": "Daily quote",
    ]
  }
}

/// Home and the deep-linked quote sheet share one request and one protected cache.
@MainActor @Observable final class TodayReading {
  static let shared = TodayReading()
  private let file = URL.cachesDirectory.appending(path: "daily-quote.json")
  private struct Copy: Codable {
    let key: String
    let reading: Reading
  }

  private(set) var key = ""
  fileprivate var quote: Reading?
  private(set) var loading = false
  private(set) var problem: String?

  func clear() {
    key = ""
    quote = nil
    loading = false
    problem = nil
    widgetProblem = nil
    try? FileManager.default.removeItem(at: file)
    WidgetLine.clear()
    WidgetCenter.shared.reloadTimelines(ofKind: WidgetLine.kind)
  }

  private(set) var widgetProblem: String?

  func publish() {
    guard let quote, let day = Calendar.current.dateInterval(of: .day, for: .now) else { return }
    let line = WidgetLine(text: quote.line, author: quote.author, expires: day.end)
    widgetProblem = nil
    guard WidgetLine.current(at: .now) != line else { return }
    if line.save() {
      WidgetCenter.shared.reloadTimelines(ofKind: WidgetLine.kind)
    } else {
      widgetProblem = "Couldn’t refresh the quote widget."
    }
  }

  func load(_ connection: Connection, key: String, replace: Bool = false) async {
    if self.key != key {
      self.key = key
      loading = false
      problem = nil
      quote = nil
      if let bytes = try? Data(contentsOf: file),
        let cached = try? JSONDecoder().decode(Copy.self, from: bytes), cached.key == key
      {
        quote = cached.reading
        publish()
      }
    }
    guard !loading, replace || quote == nil else { return }
    loading = true
    problem = nil
    defer { if self.key == key { loading = false } }
    do {
      let value: Reading = try await connection.fetch("quote", method: replace ? "POST" : "GET", json: replace ? Data("{}".utf8) : nil)
      guard self.key == key else { return }
      quote = value
      publish()
      do {
        let data = try JSONEncoder().encode(Copy(key: key, reading: value))
        try data.write(to: file, options: [.atomic, .completeFileProtection])
      } catch {
        problem = "This quote couldn’t be cached on the phone."
      }
    } catch {
      if self.key == key && !Task.isCancelled {
        problem =
          replace
          ? "Couldn’t get another quote. The current one is still here."
          : "Couldn’t load today’s quote. Check the connection and try again."
      }
    }
  }
}

struct PersonalQuote: View {
  let connection: Connection
  let date: Date
  @Environment(Session.self) private var session
  @Environment(\.reducedMotion) private var reduce
  @State private var details = false
  @State private var saving = false
  @State private var saved: Reading?
  @State private var saveProblem: String?
  private let today = TodayReading.shared

  // The credential and endpoint never appear in a cache name or file.
  private var key: String {
    let identity = Data((connection.address + "\u{0}" + connection.token).utf8)
    let digest = Data(SHA256.hash(data: identity)).base64EncodedString()
    return digest + "-" + String(Calendar.current.startOfDay(for: date).timeIntervalSince1970)
  }

  var body: some View {
    let key = key
    let current = today.key == key ? today.quote : nil
    VStack(spacing: Measure.inset) {
      if let current {
        Button {
          withAnimation(Rhythm.change(reduce)) { details.toggle() }
        } label: {
          VStack(spacing: Measure.inset) {
            Text(verbatim: current.line).font(.title3).tracking(-0.5).lineSpacing(3)
              .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Measure.gap) {
              Text(verbatim: current.author).font(TypeStyle.detail)
              Image(systemName: "chevron.down").glyph(11)
                .rotationEffect(.degrees(details ? 180 : 0))
            }.foregroundStyle(Ink.passage)
          }.contentShape(Rectangle())
        }
        .accessibilityIdentifier("Daily quote")
        .accessibilityHint(
          details ? "Hide quote details" : "Show why Bok chose it, the source, and options to save or refresh")
        if details {
          VStack(spacing: Measure.inset) {
            Text(LibraryMarkdown.inline(current.source))
              .font(TypeStyle.detail.italic()).foregroundStyle(Ink.passage).tint(Ink.Data.water)
            SelectablePassage(LibraryMarkdown.inline(current.reason), style: .subheadline, spacing: 2)
          }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .transition(Rhythm.lift(reduce))
        }
        if details && !today.loading {
          controls(current, key: key)
        }
      }
      if today.loading || today.key != key {
        WorkingLabel(title: current == nil ? "Choosing today’s quote…" : "Finding another quote…")
      } else if let problem = today.problem, details || current == nil {
        Text(problem).font(TypeStyle.caption).foregroundStyle(Ink.warning)
        Button("Try again") {
          Task { await today.load(connection, key: key, replace: current != nil) }
        }.frame(minHeight: Measure.hit)
      }
      if details, let issue = today.widgetProblem {
        Text(issue).font(TypeStyle.caption).foregroundStyle(Ink.warning)
        Button("Refresh widget") { today.publish() }.frame(minHeight: Measure.hit)
      }
      if details, let saveProblem {
        Text(saveProblem).font(TypeStyle.caption).foregroundStyle(Ink.warning)
      }
    }
    .multilineTextAlignment(.center).buttonStyle(.plain)
    .task(id: key) { await today.load(connection, key: key) }
    .onChange(of: current) { _, _ in
      details = false
      saveProblem = nil
      saved = nil
    }
    .onChange(of: session.area) { _, _ in saved = nil }
    .sensoryFeedback(Feedback.confirm, trigger: saved) { _, value in value != nil }
  }

  private func controls(_ quote: Reading, key: String) -> some View {
    HStack(spacing: Measure.gutter) {
      Button {
        Task { await today.load(connection, key: key, replace: true) }
      } label: {
        Label("Another", systemImage: "arrow.triangle.2.circlepath")
          .font(TypeStyle.detail).frame(minHeight: Measure.hit).contentShape(Rectangle())
      }.accessibilityLabel("Another quote")
      Button {
        Task { await save(quote) }
      } label: {
        Group {
          if saving {
            ProgressView().controlSize(.small)
          } else {
            Label(saved == quote ? "Saved" : "Save", systemImage: saved == quote ? "bookmark.fill" : "bookmark")
              .font(TypeStyle.detail)
          }
        }.frame(minWidth: Measure.hit, minHeight: Measure.hit).contentShape(Rectangle())
      }.accessibilityLabel(saved == quote ? "Saved to Library" : "Save quote")
        .disabled(saved == quote)
    }.foregroundStyle(Ink.secondary).disabled(saving)
  }

  private func save(_ quote: Reading) async {
    guard connection == session.connection, !saving else { return }
    saving = true
    saveProblem = nil
    defer { saving = false }
    do {
      let existing: [Item] = try await connection.fetch(
        "search", params: ["kind": "saved", "q": quote.title])
      guard session.connection == connection else { return }
      if !existing.contains(where: {
        $0.meta?.from == "Daily quote" && $0.title == quote.title && $0.body.hasPrefix(quote.line)
      }) {
        let _: Item = try await connection.fetch(
          "notes/saved", method: "POST", json: JSONEncoder().encode(quote.bookmark))
      }
      guard session.connection == connection else { return }
      saved = quote
      UIAccessibility.post(notification: .announcement, argument: "Saved to Library")
    } catch {
      if session.connection == connection { saveProblem = error.localizedDescription }
    }
  }
}
