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
  case finding, settings, usage, search, saved, mail, message, draft, train, attach, workout, words
  var id: String { rawValue }
  var title: String {
    switch self {
    case .finding: "One find"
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
  var id = UUID()
  let question: String
  var answer = ""
  var panel: Panel?
  var tools: [Event] = []
  var model: String?
  var usage: Event?
  var draft: String?
  var notice: String?
  var elapsed: Double?
  var attachmentTitle: String?
  var interrupted = false
  var context: String {
    guard let panel else { return answer }
    let rows = panel.items.map { point in
      let value = point.value.map { $0.formatted() + panel.unit }
      return [point.label, point.quantity, value].compactMap { $0 }.joined(separator: " ")
    }
    return ([answer, panel.title] + rows).joined(separator: "\n")
  }
  mutating func apply(_ e: Event) {
    switch e.type {
    case "model": model = e.label
    case "tool":
      if let index = tools.firstIndex(where: { $0.ref == e.ref }) {
        tools[index] = e
      } else {
        tools.append(e)
      }
    case "delta": answer += e.text ?? ""
    case "notice": notice = e.label
    case "usage": usage = e
    case "panel": panel = e.panel
    case "done":
      elapsed = e.elapsed
      draft = e.draft
    default: break
    }
  }
}
@MainActor @Observable final class Session {
  var connection = Connection.current()
  var visited: Set<Area> = [.home]
  var area = Area.home {
    didSet {
      if oldValue != area {
        visited.insert(area)
        composerFocused = false
      }
    }
  }
  var sheet: Sheet?
  var menu = false
  var busy = false
  var temporary = false
  var input = ""
  var thread: String?
  var searchTurn: UUID?
  var turns: [Exchange] = []
  var attachment: Item?
  var draftFor: Item?
  var mode = UserDefaults.standard.string(forKey: "mode") ?? "codex" {
    didSet { UserDefaults.standard.set(mode, forKey: "mode") }
  }
  var recent: [Item] = []
  var drafts: [Item] = []
  var warning: String?
  var hasStudio = false
  var reading: [String: CGFloat] = [:]
  var chartSelections: [UUID: Int] = [:]
  var chartTables: Set<UUID> = []
  var opening = false
  var openFailure: String?
  private var openingItem: Item?
  var featured: Item?
  var findings: [Item] = []
  var researching = false
  var researchNote = ""
  var lastRefresh = Date.distantPast
  private var refreshVersion = UUID()
  private var cached: [String: [Exchange]] = [:]
  private var order: [String] = []
  private var tasks: [UUID: Task<Void, Never>] = [:]
  private var sending: [UUID: Composition] = [:]
  private var beforeSuggestion: Composition?
  private struct Unsent {
    let draft: Composition
    var idea: Suggestion?
    var previous: Composition?
  }
  private var unsent: [Unsent] = []
  var staged: Suggestion?
  var showingSuggestions = false
  var editEpoch = 0
  var account = UUID()
  var composerFocused = false
  var composerBoundary: CGFloat = 0
  var editing: Item?
  var trainingDate = Date()
  var dailyRefresh = 0
  private var selection = UUID()
  private struct Composition {
    let text: String
    let attachment: Item?
    let draft: Item?
    let temporary: Bool
    var nonempty: Bool { !text.isEmpty || attachment != nil }
  }
  private var compositions: [String: Composition] = [:]
  var localEdits: [String: String] = [:]
  var checks: [UUID: Set<Int>] = [:]
  func resetAccount() {
    for task in tasks.values { task.cancel() }
    tasks.removeAll()
    sending.removeAll()
    clear()
    cached.removeAll()
    order.removeAll()
    account = UUID()
    refreshVersion = UUID()
    hasStudio = false
    beforeSuggestion = nil
    unsent.removeAll()
    staged = nil
    showingSuggestions = false
    featured = nil
    findings = []
    researching = false
    researchNote = ""
    reading.removeAll()
    chartSelections.removeAll()
    chartTables.removeAll()
    lastRefresh = .distantPast
    compositions.removeAll()
    localEdits.removeAll()
    checks.removeAll()
    editing = nil
    recent = []
    drafts = []
  }
  func review(_ id: String) async {
    guard let c = connection else { return }
    do {
      let row: Item = try await c.fetch("records/" + id)
      guard self.connection?.token == c.token else { return }
      guard row.kind == "draft" else {
        warning = "This draft has already left the review queue."
        return
      }
      editing = row
      sheet = .draft
    } catch { warning = error.localizedDescription }
  }

  private var composition: Composition {
    .init(text: input, attachment: attachment, draft: draftFor, temporary: temporary)
  }
  private func restore(_ value: Composition?) {
    input = value?.text ?? ""
    attachment = value?.attachment
    draftFor = value?.draft
  }
  private func discardLocalState(_ history: [Exchange]) {
    for turn in history {
      checks[turn.id] = nil
      chartSelections[turn.id] = nil
      chartTables.remove(turn.id)
    }
  }
  func switchPrivacy() {
    guard turns.isEmpty, draftFor == nil else { return }
    // The draft hasn't been sent. Only its destination changes.
    temporary.toggle()
  }
  func stage(_ idea: Suggestion) {
    if staged == nil { beforeSuggestion = composition }
    staged = idea
    restore(nil)
    input = idea.question
    editEpoch += 1
    showingSuggestions = false
    composerFocused = true
  }
  func cancelSuggestion() {
    guard staged != nil else { return }
    if let prior = beforeSuggestion { temporary = prior.temporary }
    restore(beforeSuggestion)
    beforeSuggestion = nil
    staged = nil
    composerFocused = false
    showingSuggestions = true
    editEpoch += 1
  }
  private func remember(_ id: String, _ values: [Exchange]) {
    order.removeAll { $0 == id }
    order.append(id)
    cached[id] = values
    if order.count > 10,
      let evict = order.first(where: { key in
        if let turn = cached[key]?.last { return tasks[turn.id] == nil }
        return true
      })
    {
      order.removeAll { $0 == evict }
      cached[evict] = nil
    }
  }
  func fresh() {
    let blank = thread == nil && turns.isEmpty && !temporary
    if blank && (!input.isEmpty || attachment != nil) {
      menu = false
      area = .home
      composerFocused = true
      return
    }
    clear()
    if let held = unsent.popLast() {
      restore(held.draft)
      staged = held.idea
      beforeSuggestion = held.previous
    }
  }
  func clear() {
    showingSuggestions = false
    if temporary {
      stop()
      discardLocalState(turns)
      parkOriginalDraft()
    } else {
      if let thread {
        compositions[thread] = composition.nonempty ? composition : nil
        if !turns.isEmpty { remember(thread, turns) }
      } else if staged != nil || composition.nonempty {
        // New questions have no thread ID yet. Keep independent drafts in memory,
        // including edits to suggestions. Never park Temporary input here.
        unsent.append(
          Unsent(
            draft: composition, idea: staged,
            previous: beforeSuggestion?.temporary == true ? nil : beforeSuggestion))
      }
    }
    staged = nil
    beforeSuggestion = nil
    busy = false
    opening = false
    openingItem = nil
    openFailure = nil
    selection = UUID()
    thread = nil
    searchTurn = nil
    turns = []
    restore(nil)
    composerFocused = false
    temporary = false
    area = .home
    menu = false
    sheet = nil
    warning = nil
  }
  private func failed(_ id: UUID, _ target: String?, _ message: String) {
    let backup = sending.removeValue(forKey: id)
    tasks[id] = nil
    if turns.last?.id == id {
      busy = false
      turns[turns.count - 1].notice = message
      turns[turns.count - 1].interrupted = true
      if input.isEmpty && attachment == nil { restore(backup) }
    } else if let target, var history = cached[target], history.last?.id == id {
      history[history.count - 1].notice = message
      history[history.count - 1].interrupted = true
      cached[target] = history
      if compositions[target] == nil { compositions[target] = backup }
    }
  }
  func stop() {
    guard busy, let last = turns.last?.id else { return }
    tasks[last]?.cancel()
    failed(last, thread, "Stopped")
  }
  private struct Home: Decodable, Sendable {
    let studio: Bool
    let recent, drafts: [Item]
    let shelf: Shelf
  }
  func refresh() async {
    guard let connection else { return }
    let version = UUID()
    refreshVersion = version
    do {
      let home: Home = try await connection.fetch("home")
      guard version == refreshVersion, !Task.isCancelled else { return }
      recent = home.recent
      drafts = home.drafts
      hasStudio = home.studio
      apply(home.shelf)
      lastRefresh = Date()
      #if DEBUG && !targetEnvironment(simulator)
        try? Data("connected".utf8).write(
          to: URL.cachesDirectory.appending(path: "connected.private"),
          options: [.atomic, .completeFileProtection])
      #endif
    } catch {
      if !Task.isCancelled && version == refreshVersion { warning = error.localizedDescription }
    }
  }
  func apply(_ shelf: Shelf) {
    findings = shelf.items
    if sheet != .finding { featured = findings.first { $0.id == shelf.featured } }
  }
  func retryOpening() {
    guard let item = openingItem else { return }
    Task { await open(item) }
  }
  func open(_ item: Item) async {
    guard let connection else { return }
    let target = item.meta?.match.flatMap { UUID(uuidString: $0) }
    if thread == item.id && !turns.isEmpty {
      searchTurn = target
      sheet = nil
      area = .home
      menu = false
      return
    }
    clear()
    let request = UUID()
    selection = request
    thread = item.id
    searchTurn = target
    openingItem = item
    restore(compositions[item.id])
    if let prior = cached.removeValue(forKey: item.id), !prior.isEmpty {
      turns = prior
      busy = tasks[prior.last!.id] != nil
      return
    }
    opening = true
    defer { if request == selection { opening = false } }
    do {
      let previous: [StoredTurn] = try await connection.fetch("threads/" + item.id)
      guard request == selection else { return }
      if previous.isEmpty {
        openFailure = "This conversation is no longer available."
        return
      }
      let visible = previous.enumerated().compactMap { index, value -> StoredTurn? in
        guard index + 1 < previous.count, value.answer.isEmpty,
          value.result.status == "interrupted", value.result.panel == nil,
          value.question == previous[index + 1].question,
          value.result.attachmentTitle == previous[index + 1].result.attachmentTitle
        else { return value }
        return nil
      }
      turns = visible.map {
        let stopped = ["pending", "interrupted"].contains($0.result.status ?? "")
        return Exchange(
          id: UUID(uuidString: $0.id) ?? UUID(), question: $0.question, answer: $0.answer,
          panel: $0.result.panel, model: $0.result.model, draft: $0.result.draft,
          notice: stopped ? "Interrupted" : nil, elapsed: $0.result.elapsed,
          attachmentTitle: $0.result.attachmentTitle,
          interrupted: stopped)
      }
    } catch { if request == selection { openFailure = error.localizedDescription } }
  }
  private func parkOriginalDraft() {
    guard let prior = beforeSuggestion, !prior.temporary, prior.nonempty else { return }
    unsent.append(Unsent(draft: prior))
  }

  func send() {
    guard let connection else {
      sheet = .settings
      return
    }
    let q = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty, !busy, !opening else { return }
    guard q.count <= 12000 else {
      warning = "Shorten the message to 12,000 characters."
      return
    }
    selection = UUID()
    let current = Exchange(question: q, attachmentTitle: attachment?.title)
    let id = current.id
    let target = temporary ? nil : (thread ?? UUID().uuidString.lowercased())
    var payload: [String: Any] = [
      "turn": id.uuidString, "question": q, "temporary": temporary, "mode": mode,
    ]
    if temporary {
      payload["previous"] = turns.filter { !$0.interrupted }.suffix(6).map {
        ["question": $0.question, "answer": String($0.context.prefix(32000))]
      }
    } else if let target {
      payload["thread"] = target
      compositions[target] = nil
    }
    if let attachment { payload["attach"] = [attachment.id] }
    if let draftFor, !temporary { payload["draft_for"] = draftFor.id }
    guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
    parkOriginalDraft()
    staged = nil
    beforeSuggestion = nil
    showingSuggestions = false
    sending[id] = composition
    thread = target
    // Sending the same question after an empty interruption replaces its placeholder.
    if let prior = turns.last, prior.interrupted, prior.answer.isEmpty, prior.panel == nil,
      prior.question == q, prior.attachmentTitle == current.attachmentTitle
    {
      turns.removeLast()
    }
    turns.append(current)
    if let target {
      let title =
        recent.first(where: { $0.id == target })?.title
        ?? String((turns.first?.question ?? q).prefix(160))
      recent.removeAll { $0.id == target }
      recent.insert(
        Item(
          id: target, kind: "chat", title: title, body: "",
          date: Date.now.ISO8601Format(), source: "Chat"), at: 0)
    }
    busy = true
    restore(nil)
    area = .home
    warning = nil
    tasks[id] = Task {
      do {
        try await connection.stream(data) { [weak self] event in
          guard let self, self.tasks[id] != nil else { return }
          if self.turns.last?.id == id {
            self.turns[self.turns.count - 1].apply(event)
          } else if let target, let count = self.cached[target]?.count, count > 0,
            self.cached[target]?.last?.id == id
          {
            self.cached[target]?[count - 1].apply(event)
          }
        }
        guard !Task.isCancelled else { return }
        self.tasks[id] = nil
        self.sending[id] = nil
        if self.turns.last?.id == id { self.busy = false }
        if target != nil { await self.refresh() }
      } catch {
        if !Task.isCancelled { self.failed(id, target, error.localizedDescription) }
      }
    }
  }
  func ask(about item: Item, draft: Bool = false) {
    if !draft
      && (temporary || (thread == nil && turns.isEmpty && attachment == nil && staged == nil))
    {
      area = .home
      sheet = nil
      menu = false
      attachment = item
      composerFocused = true
      return
    }
    clear()
    attachment = item
    if draft {
      draftFor = item
      input = "Draft a reply saying "
    }
    composerFocused = true
  }
}
