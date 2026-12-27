import ParallaxLogic
import SwiftUI

struct ModelCatalogue: Decodable, Sendable {
  struct Choice: Decodable, Identifiable, Sendable {
    let id, name, standard: String
    let efforts: [String]
  }
  let models: [Choice]
  let defaults: [String: String]
  func lookup(_ id: String?) -> Choice? { models.first { $0.id == id } }
}

enum AnswerMode: String, CaseIterable {
  case codex, studio, auto

  var name: String {
    switch self {
    case .codex: "Codex"
    case .studio: "Mac Studio"
    case .auto: "Automatic"
    }
  }
  var detail: String {
    switch self {
    case .codex: "Searches the web when useful"
    case .studio: "Local model without web access"
    case .auto: "Studio chooses a mode for each question"
    }
  }
  var needsStudio: Bool { self == .studio || self == .auto }
}

enum Area: String, CaseIterable, Identifiable {
  case home = "Home"
  case health = "Health"
  case library = "Library"
  var id: Self { self }
  var symbol: String {
    switch self {
    case .home: "house.fill"
    case .health: "heart"
    case .library: "circle.grid.2x2"
    }
  }
}
enum Sheet: String, Identifiable {
  case passage, finding, settings, usage, search, saved, mail, message, draft, train, attach,
    workout, words, plans
  var id: String { rawValue }
  var title: String {
    switch self {
    case .passage: "Today’s line"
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
  var draftSource: String?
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
  var connection: Connection?
  init() {
    do { connection = try Connection.current() } catch { warning = error.localizedDescription }
  }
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
  private(set) var sentCount = 0
  private var editor = DraftBook<Item>()
  var temporary: Bool { editor.current.temporary }
  var input: String {
    get { editor.text }
    set { editor.text = newValue }
  }
  var staged: Suggestion? {
    guard let id = editor.suggestionID else { return nil }
    return Suggestion.ideas.first { $0.id == id }
  }
  var shellOnce = false
  var thread: String?
  var searchTurn: UUID?
  var turns: [Exchange] = []
  var attachment: Item? { editor.current.attachment }
  var draftFor: Item? { editor.current.replyTo }
  func attach(_ source: Item?) { editor.attach(source) }
  var catalogue: ModelCatalogue?
  var catalogueProblem: String?
  var pickedModel: String? {
    get { editor.model }
    set { editor.model = newValue }
  }
  var pickedEffort: String? {
    get { editor.effort }
    set { editor.effort = newValue }
  }
  var currentPurpose: String { draftFor != nil ? "mail" : "chat" }
  var selectedModel: ModelCatalogue.Choice? {
    guard !mode.needsStudio, let catalogue else { return nil }
    return catalogue.lookup(pickedModel ?? catalogue.defaults[currentPurpose])
  }
  private var loadingCatalogue: UUID?
  func loadModels() async {
    guard let c = connection else { return }
    let request = UUID()
    loadingCatalogue = request
    catalogueProblem = nil
    do {
      let value: ModelCatalogue = try await c.fetch("models")
      guard loadingCatalogue == request, !Task.isCancelled, connection?.address == c.address,
        connection?.token == c.token
      else {
        return
      }
      catalogue = value
    } catch {
      guard loadingCatalogue == request, !Task.isCancelled, connection?.address == c.address,
        connection?.token == c.token
      else {
        return
      }
      catalogue = nil
      catalogueProblem = "Couldn’t load Codex models. " + error.localizedDescription
    }
  }
  var mode = AnswerMode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .codex {
    didSet {
      if oldValue != mode {
        pickedEffort = nil
        if mode.needsStudio { pickedModel = nil }
        UserDefaults.standard.set(mode.rawValue, forKey: "mode")
      }
    }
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
  private var sending: [UUID: MessageDraft<Item>] = [:]
  var showingSuggestions = false
  var editEpoch = 0
  var account = UUID()
  var composerFocused = false
  var composerBoundary: CGFloat = 0
  var editing: Item?
  var libraryItem: Item?
  var trainingDate = Date()
  var dailyRefresh = 0
  private var selection = UUID()
  var localEdits: [String: String] = [:]
  var checks: [UUID: Set<Int>] = [:]
  func resetAccount() {
    UserDefaults.standard.removeObject(forKey:"pendingUpdates")
    UserDefaults.standard.removeObject(forKey:"updatesError")
    for task in tasks.values { task.cancel() }
    tasks.removeAll()
    sending.removeAll()
    clear()
    cached.removeAll()
    order.removeAll()
    account = UUID()
    catalogue = nil
    catalogueProblem = nil
    loadingCatalogue = nil
    refreshVersion = UUID()
    hasStudio = false
    editor = DraftBook()
    showingSuggestions = false
    featured = nil
    findings = []
    researching = false
    researchNote = ""
    reading.removeAll()
    chartSelections.removeAll()
    chartTables.removeAll()
    lastRefresh = .distantPast
    localEdits.removeAll()
    checks.removeAll()
    editing = nil
    libraryItem = nil
    recent = []
    drafts = []
  }
  func review(_ id: String) async {
    guard let c = connection else {
      warning = "Connect a server in Settings to review drafts."
      return
    }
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

  private func discardLocalState(_ history: [Exchange]) {
    for turn in history {
      checks[turn.id] = nil
      chartSelections[turn.id] = nil
      chartTables.remove(turn.id)
    }
  }
  func switchPrivacy() {
    guard turns.isEmpty, thread == nil else { return }
    editor.togglePrivacy()
  }
  func stage(_ idea: Suggestion) {
    guard thread == nil, turns.isEmpty, draftFor == nil else { return }
    editor.suggest(id: idea.id, text: idea.question)
    editEpoch += 1
    showingSuggestions = false
    composerFocused = true
  }
  func cancelSuggestion() {
    guard staged != nil else { return }
    editor.discardSuggestion()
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
    editor.resume()
  }
  func openUpdates() async {
    guard let c=connection else{return}
    do {
      let item: Item=try await c.fetch("updates")
      guard c==connection else{return}
      if thread==item.id && busy { warning="Finish your current answer to reload updates."; return }
      if thread==item.id {clear()}
      cached.removeValue(forKey:item.id)
      await open(item)
    } catch {warning=error.localizedDescription}
  }
  func clear() {
    shellOnce=false
    showingSuggestions = false
    if temporary {
      stop()
      discardLocalState(turns)
    } else if let thread, !turns.isEmpty {
      remember(thread, turns)
    }
    editor.leave(thread: thread)
    busy = false
    opening = false
    openingItem = nil
    openFailure = nil
    selection = UUID()
    thread = nil
    searchTurn = nil
    turns = []
    composerFocused = false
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
      if let backup { editor.recover(backup) }
    } else if let target, var history = cached[target], history.last?.id == id {
      history[history.count - 1].notice = message
      history[history.count - 1].interrupted = true
      cached[target] = history
      if let backup { editor.recover(backup, inBackground: target) }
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
    guard let connection else {
      warning = "Connect a server in Settings to open chats."
      return
    }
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
    editor.resume(thread: item.id)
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
  func send() async {
    guard let connection else {
      sheet = .settings
      return
    }
    guard !busy, !opening, openFailure == nil else { return }
    guard !mode.needsStudio || hasStudio else {
      warning = "This mode needs a configured Mac Studio. Choose Codex to continue."
      return
    }
    let q = editor.current.question
    guard !q.isEmpty else { return }
    guard !editor.current.isTooLong else {
      warning = "Shorten the message to 12,000 characters."
      return
    }
    selection = UUID()
    var current = Exchange(
      question: q, attachmentTitle: attachment?.title, draftSource: draftFor?.id)
    // When the final reply was lost, check whether the server already committed the draft.
    if let source = draftFor?.id, let thread, let prior = turns.last, prior.interrupted,
      prior.draftSource == source, prior.question == q
    {
      let request = selection
      opening = true
      defer { if selection == request { opening = false } }
      do {
        let history: [StoredTurn] = try await connection.fetch("threads/" + thread)
        guard selection == request, editor.current.question == q, source == draftFor?.id else {
          return
        }
        let stored = history.first { UUID(uuidString: $0.id) == prior.id }
        if let stored, stored.result.status == "complete" {
          guard stored.result.draft != nil else {
            throw Failure("The previous reply had no draft.")
          }
          current.id = prior.id
          current.answer = stored.answer
          current.model = stored.result.model
          current.draft = stored.result.draft
          current.elapsed = stored.result.elapsed
          turns[turns.count - 1] = current
          _ = editor.submit()
          warning = "The draft was already saved."
          Task { await refresh() }
          return
        }
        if stored?.result.status == "pending" {
          throw Failure("This draft is still being prepared.")
        }
        if stored == nil { current.id = prior.id }
        turns.removeLast()
      } catch {
        if request == selection { warning = error.localizedDescription }
        return
      }
    }
    let id = current.id
    let target = temporary ? nil : (thread ?? UUID().uuidString.lowercased())
    var payload: [String: Any] = [
      "turn": id.uuidString, "question": q, "temporary": temporary, "mode": mode.rawValue,
    ]
    if temporary {
      payload["previous"] = turns.filter { !$0.interrupted }.suffix(6).map {
        ["question": $0.question, "answer": String($0.context.prefix(32000))]
      }
    } else if let target {
      payload["thread"] = target
    }
    if !mode.needsStudio {
      if let pickedModel { payload["model"] = pickedModel }
      if let pickedEffort {
        guard let selectedModel, selectedModel.efforts.contains(pickedEffort) else {
          warning = "Check the reasoning effort for the selected model."
          return
        }
        payload["model"] = selectedModel.id
        payload["effort"] = pickedEffort
      }
    }
    if shellOnce {
      guard mode == .codex, thread == nil, !temporary, attachment == nil, draftFor == nil else {
        shellOnce=false
        warning="Shell turned off. It requires a fresh Codex chat without attachments."
        return
      }
      payload["shell"]=true
      shellOnce=false
    }
    if let attachment { payload["attach"] = [attachment.id] }
    if let draftFor, !temporary { payload["draft_for"] = draftFor.id }
    guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
      warning = "Couldn’t prepare the question."
      return
    }
    guard let draft = editor.submit() else { return }
    showingSuggestions = false
    sending[id] = draft
    sentCount += 1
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
      editor.attach(item)
      composerFocused = true
      return
    }
    clear()
    editor.attach(item, forReply: draft)
    if draft {
      input = "Draft a reply saying "
    }
    composerFocused = true
  }
}
