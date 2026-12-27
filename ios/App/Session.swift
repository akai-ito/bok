import SwiftUI

enum Area: String, CaseIterable, Identifiable {
  case home = "Home"
  case plans = "Plans"
  case health = "Health"
  case tools = "Tools"
  var id: Self { self }
  var symbol: String {
    switch self {
    case .home: "house.fill"
    case .plans: "calendar"
    case .health: "heart"
    case .tools: "circle.grid.2x2"
    }
  }
}
enum Sheet: String, Identifiable {
  case settings, usage, search, saved, mail, message, draft, train, attach, workout, words
  var id: String { rawValue }
  var title: String {
    switch self {
    case .usage: "Server activity"
    case .saved: "Saved"
    case .mail: "Mail"
    case .message: "Messages"
    case .draft: "Drafts"
    case .train: "Discoveries"
    case .attach: "Attach"
    case .workout: "Log training"
    case .words: "Word practice"
    default: rawValue.capitalized
    }
  }
}
struct Exchange: Identifiable {
  let id = UUID()
  let question: String
  var answer = ""
  var panel: Panel?
  var tools: [Event] = []
  var model: String?
  var usage: Event?
  var draft: String?
  var notice: String?
  var elapsed: Double?
}
@MainActor @Observable final class Session {
  var connection = Connection.current()
  var area = Area.home
  var sheet: Sheet?
  var menu = false
  var busy = false
  var temporary = false
  var input = ""
  var thread: String?
  var turns: [Exchange] = []
  var attachment: Item?
  var draftFor: Item?
  var mode = UserDefaults.standard.string(forKey: "mode") ?? "codex" {
    didSet { UserDefaults.standard.set(mode, forKey: "mode") }
  }
  var recent: [Item] = []
  var drafts: [Item] = []
  var warning: String?
  var active: Task<Void, Never>?
  var composerFocused = false
  var editing: Item?
  var trainingDate = Date()
  var dailyRefresh = 0
  private var selection = UUID()

  func clear() {
    selection = UUID()
    stop()
    thread = nil
    turns = []
    attachment = nil
    draftFor = nil
    input = ""
    temporary = false
    area = .home
    menu = false
    sheet = nil
    warning = nil
  }
  func stop() {
    active?.cancel()
    if busy, !turns.isEmpty { turns[turns.count - 1].notice = "Stopped" }
    busy = false
  }
  func refresh() async {
    guard let connection else { return }
    do {
      async let a: [Item] = connection.fetch("search", params: ["kind": "chat", "limit": "25"])
      async let b: [Item] = connection.fetch("search", params: ["kind": "draft", "limit": "200"])
      let response = try await (a, b)
      guard self.connection?.token == connection.token else { return }
      (recent, drafts) = response
    } catch { if !Task.isCancelled { warning = error.localizedDescription } }
  }
  func open(_ item: Item) async {
    guard let connection else { return }
    do {
      let opening = UUID()
      selection = opening
      let originalInput = input
      let previous: [StoredTurn] = try await connection.fetch("threads/" + item.id)
      guard !Task.isCancelled, opening == selection, self.connection?.address == connection.address,
        self.connection?.token == connection.token, input == originalInput
      else { return }
      clear()
      thread = item.id
      turns = previous.map {
        Exchange(
          question: $0.question, answer: $0.answer, panel: $0.result.panel, model: $0.result.model,
          draft: $0.result.draft, notice: ($0.result.status == "interrupted" ? "Interrupted" : nil),
          elapsed: $0.result.elapsed)
      }
    } catch { warning = error.localizedDescription }
  }
  func send() {
    guard let connection else {
      sheet = .settings
      return
    }
    let q = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty, !busy else { return }
    selection = UUID()
    let current = Exchange(question: q)
    var payload: [String: Any] = [
      "turn": current.id.uuidString, "question": q, "temporary": temporary, "mode": mode,
    ]
    if temporary {
      payload["previous"] = turns.suffix(6).filter { $0.notice == nil }.map {
        ["question": $0.question, "answer": $0.answer]
      }
    } else if let thread {
      payload["thread"] = thread
    }
    if let attachment { payload["attach"] = [attachment.id] }
    if let draftFor, !temporary { payload["draft_for"] = draftFor.id }
    guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
    turns.append(current)
    busy = true
    input = ""
    area = .home
    warning = nil
    active = Task {
      do {
        try await connection.stream(data) { [weak self] event in
          guard let self, self.turns.last?.id == current.id else { return }
          self.update(event)
        }
        guard !Task.isCancelled else { return }
        busy = false
        attachment = nil
        draftFor = nil
        if !temporary { await refresh() }
      } catch {
        guard !Task.isCancelled, turns.last?.id == current.id else { return }
        busy = false
        turns[turns.count - 1].notice = error.localizedDescription
        if input.isEmpty { input = q }
      }
    }
  }
  func update(_ e: Event) {
    let i = turns.count - 1
    switch e.type {
    case "start": if !temporary { thread = e.thread }
    case "model": turns[i].model = e.label
    case "tool":
      turns[i].tools.removeAll { $0.ref == e.ref }
      turns[i].tools.append(e)
    case "delta": turns[i].answer += e.text ?? ""
    case "notice": turns[i].notice = e.label
    case "usage": turns[i].usage = e
    case "panel": turns[i].panel = e.panel
    case "done":
      turns[i].elapsed = e.elapsed
      turns[i].draft = e.draft
    default: break
    }
  }
  func ask(about item: Item, draft: Bool = false) {
    clear()
    attachment = item
    if draft {
      draftFor = item
      input = "Draft a reply saying "
    }
    composerFocused = true
  }
}
