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
    case .studio: "Local model without built-in web search"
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
  case chats, passage, settings, usage, search, saved, mail, message, draft, train, attach,
    workout, plans
  var id: String { rawValue }
  var title: String {
    switch self {
    case .passage: "Today’s line"
    case .usage: "Server activity"
    case .saved: "Saved"
    case .mail: "Mail"
    case .message: "Messages"
    case .draft: "Drafts"
    case .train: "Discoveries"
    case .attach: "Attach"
    case .workout: "Log training"
    default: rawValue.capitalized
    }
  }
}
struct Exchange: CallTurn {
  var id = UUID()
  let question: String
  var isUpdate = false
  var updateDate: String?
  var answer = ""
  var surface: AnswerMessage?
  var canvas: LiveAnswer?
  var citations: [WebLink] = []
  var format: FormatDecision?
  var files: [ReplyFile] = []
  var tools: [Event] = []
  var model: String?
  var usage: Event.UsageRecord?
  var draft: String?
  var notice: String?
  var elapsed: Double?
  var attachmentTitle: String?
  var attachmentID: String?
  var localFiles: [DraftFile] = []
  var uploads: [ReplyFile] = []
  var interrupted = false
  var disconnected = false
  var steerable = false
  var steers: [SteerMessage] = []
  var fullQuestion: String {
    ([question] + steers.map(\.text)).joined(separator: "\n")
  }
  mutating func include(_ messages: [SteerMessage]) {
    // Receipts, live events and reconnect replays may arrive in any order.
    for message in messages where !steers.contains(where: { $0.id == message.id }) {
      steers.append(message)
    }
  }
  var replay = 0
  var draftSource: String?
  func readable(checks: [ControlKey: Set<Int>], forModel: Bool = false) -> String {
    let blocks = (surface?.items ?? []).map { node -> String in
      let panel = node.panel
      let progress = checks[ControlKey(turn: id, node: node.id)]
      guard panel.kind == .list, !forModel || progress != nil else { return panel.readable }
      let rows = panel.items.enumerated().map { index, point in
        (progress?.contains(index) == true ? "☑ " : "☐ ") + panel.readableRow(point)
      }
      return ([panel.title] + rows).joined(separator: "\n")
    }
    let text = ([answer] + blocks).filter { !$0.isEmpty }.joined(separator: "\n\n")
    if forModel { return text }
    return text.replacingOccurrences(
      of: #"\[([^\]\n]*)\]\(bok-upload:[a-fA-F0-9-]+\)"#, with: "$1", options: .regularExpression)
  }
  mutating func apply(_ e: Event) {
    switch e.type {
    case "steerable": steerable = true
    case "revision":
      answer = ""
      surface = nil
      canvas = nil
      notice = nil
      replay += 1
    case "model": model = e.label
    case "tool":
      if let index = tools.firstIndex(where: { $0.ref == e.ref }) {
        tools[index] = e
      } else {
        tools.append(e)
      }
    case "delta": answer += e.text ?? ""
    case "notice": notice = e.label
    case "usage":
      usage = Event.UsageRecord(input: e.input, output: e.output, cached: e.cached, cost: e.cost)
    case "canvas": canvas = e.canvas
    case "panel": surface = e.panel
    case "done", "snapshot":
      steerable = false
      if let canvas = e.canvas { self.canvas = canvas }
      if e.type == "snapshot" {
        answer = e.text ?? ""
        surface = e.panel
        model = e.model
        usage = e.usage
      }
      if let notice = e.notice { self.notice = notice }
      files = e.files ?? []
      if let uploaded = e.uploads, !uploaded.isEmpty {
        uploads = uploaded
        localFiles = []
      }
      tools = e.tools ?? tools.filter { $0.label != "Progress" && $0.label != "Working" }
      citations = e.citations ?? []
      format = e.format
      elapsed = e.elapsed
      draft = e.draft
    default: break
    }
  }
}
@MainActor @Observable final class Session {
  let notebookLinks = NotebookLinks()
  let edits = AnswerEdits()
  var liveVoice: VoiceCall?
  var connection: Connection? {
    didSet { if connection != oldValue { liveVoice?.stop(source: "server changed") } }
  }
  private var callSubmissions = Set<String>()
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
  func acceptDictation(_ text: String) {
    input = text
    editor.markDictated()
    editEpoch += 1
  }

  var thread: String?
  var searchTurn: UUID?
  var turns: [Exchange] = []
  var attachment: Item? { editor.current.attachment }
  var localFiles: [DraftFile] { editor.current.uploads }
  func removeFile(_ file: DraftFile) { editor.removeFile(file.id) }
  func addFiles(_ files: [DraftFile]) {
    guard editor.addFiles(files) else {
      warning = "Choose up to six nonempty files, \(DraftFile.maxMiB) MB in total."
      return
    }
    sheet = nil
    composerFocused = true
  }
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
  private(set) var chatActivity = ChatActivity.load() {
    didSet { if chatActivity != oldValue { chatActivity.save() } }
  }
  var visibleChat: String? {
    didSet { if let visibleChat { chatActivity.read(visibleChat) } }
  }
  var drafts: [Item] = []
  var warning: String?
  var hasStudio = false
  var reading: [String: CGFloat] = [:]
  var chartSelections: [UUID: Int] = [:]
  var chartTables: Set<UUID> = []
  var opening = false
  var openFailure: String?
  private var openingItem: Item?
  var findings: [Item] = []
  var researching = false
  var researchNote = ""
  var lastRefresh = Date.distantPast
  private var refreshVersion = UUID()
  private var cached: [String: [Exchange]] = [:]
  private var order: [String] = []
  private var tasks: [UUID: Task<Void, Never>] = [:]
  private var sending: [UUID: MessageDraft<Item>] = [:]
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
    liveVoice?.stop(source: "account reset")
    callSubmissions.removeAll()
    notebookLinks.clear()
    UserDefaults.standard.removeObject(forKey: "motJuste")
    UserDefaults.standard.removeObject(forKey: "motJusteSkips")
    visibleChat = nil
    chatActivity = ChatActivity()
    TodayReading.shared.clear()
    lastSeenUpdate = ""
    recentPlans = nil
    UserDefaults.standard.removeObject(forKey: "pendingThread")
    UserDefaults.standard.removeObject(forKey: "pendingReview")
    Task { await ItemReminder.clearAccount() }
    searchTerm = ""
    searchScope = ""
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
    findings = []
    researching = false
    researchNote = ""
    reading.removeAll()
    chartSelections.removeAll()
    chartTables.removeAll()
    lastRefresh = .distantPast
    localEdits.removeAll()
    checks.removeAll()
    edits.reset()
    editing = nil
    libraryItem = nil
    latestUpdate = nil
    recent = []
    drafts = []
  }
  func review(_ id: String) async {
    guard let c = connection else {
      warning = "Connect a server in Settings to review this item."
      return
    }
    do {
      let row: Item = try await c.fetch("records/" + id)
      guard self.connection?.token == c.token else { return }
      if row.kind == "discovery" {
        guard row.meta?.state != "dismissed" else {
          warning = "This discovery was dismissed."
          return
        }
        menu = false
        libraryItem = row
        sheet = .train
        return
      }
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

  // Reserve an identity before microphone permission, so even a first utterance
  // received from another screen has exactly one destination.
  func reserveCallThread() -> String {
    if let thread { return thread }
    let target = UUID().uuidString.lowercased()
    thread = target
    rememberSelection()
    return target
  }

  func withCallHistory<T>(_ target: String, _ change: (inout [Exchange]) -> T) -> T {
    if thread == target { return change(&turns) }
    return change(&cached[target, default: []])
  }

  func returnToCall() {
    guard let call = liveVoice, call.matches(self) else { return }
    if thread != call.thread {
      clear()
      thread = call.thread
      turns = cached.removeValue(forKey: call.thread) ?? []
      resumeEditor(call.thread)
    }
    searchTurn = nil
    menu = false
    sheet = nil
    area = .home
  }

  func releaseCallThread(_ target: String) {
    guard liveVoice?.thread != target, !callSubmissions.contains(target),
      (thread == target ? turns : cached[target] ?? []).isEmpty
    else { return }
    // A call that never produced a message shouldn't leave a phantom chat.
    if thread == target { thread = nil }
    else { editor.releaseUnsent(thread: target) }
    cached[target] = nil
    order.removeAll { $0 == target }
    choices[target] = nil
  }

  private func remember(_ id: String, _ values: [Exchange]) {
    order.removeAll { $0 == id }
    order.append(id)
    cached[id] = values
    if order.count > 10,
      let evict = order.first(where: { key in
        if liveVoice?.thread == key || callSubmissions.contains(key) { return false }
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
      if item.id == liveVoice?.thread { returnToCall(); return }
      if thread==item.id && busy { warning="Finish your current answer to reload updates."; return }
      if thread==item.id {clear()}
      cached.removeValue(forKey:item.id)
      await open(item)
    } catch {warning=error.localizedDescription}
  }
  func clear() {
    if temporary {
      edits.clearTemporary()
      stop()
      discardLocalState(turns)
    } else if let thread, !turns.isEmpty || liveVoice?.thread == thread || callSubmissions.contains(thread) {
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
    if let target { chatActivity.finish(id, in: target, completed: false, visible: false) }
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
  struct UpdatePreview: Decodable, Sendable { let body, date: String }
  var recentPlans: (day: Date, refreshed: Date, entries: [Date: [CalendarEntry]])?
  var latestUpdate: UpdatePreview?
  var searchTerm = ""
  var searchScope = ""
  var lastSeenUpdate = UserDefaults.standard.string(forKey: "seenUpdate") ?? "" {
    didSet { UserDefaults.standard.set(lastSeenUpdate, forKey: "seenUpdate") }
  }
  private struct Home: Decodable, Sendable {
    let update: UpdatePreview?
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
      latestUpdate = home.update
      // A refresh may arrive before the server has registered a new turn.
      let ids = Set(home.recent.map(\.id))
      let starting = recent.filter {
        !ids.contains($0.id) && chatActivity.running[$0.id].map { sending[$0] != nil } == true
      }
      recent = starting + home.recent
      drafts = home.drafts
      hasStudio = home.studio
      findings = home.shelf.items
      lastRefresh = Date()
    } catch {
      if !Task.isCancelled && version == refreshVersion { warning = error.localizedDescription }
    }
  }
  func changeChat(_ item: Item, action: ChatChange) async throws {
    guard let c = connection else { throw Failure("Connect to the server to manage chats.") }
    let id = item.id
    if liveVoice?.thread == id || callSubmissions.contains(id) {
      switch action {
      case .rename: break
      case .archive, .delete: throw Failure("End the call before archiving or deleting this chat.")
      }
    }
    let history = thread == id ? turns : cached[id] ?? []
    if let last = history.last, tasks[last.id] != nil {
      throw Failure("Wait for this answer to finish first.")
    }
    let data: Data?
    switch action {
    case .rename(let title): data = try JSONEncoder().encode(["title": title])
    case .archive(let value): data = try JSONEncoder().encode(["archived": value])
    case .delete: data = nil
    }
    let result: [String: Bool] = try await c.fetch(
      "threads/" + id, method: data == nil ? "DELETE" : "PATCH", json: data)
    guard c == connection, result["ok"] == true else {
      throw Failure("The chat couldn’t be updated.")
    }
    if case .delete = action {
      chatActivity.remove(id)
      if thread == id {
        let page = sheet
        let drawer = menu
        clear()
        menu = drawer
        sheet = page
      }
      cached[id] = nil
      order.removeAll { $0 == id }
      reading[id] = nil
      discardLocalState(history)
      edits.forget(id)
    }
    await refresh()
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
    if liveVoice?.thread == item.id {
      returnToCall()
      searchTurn = target
      return
    }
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
          value.result.status == "interrupted", value.result.panel == nil, value.result.canvas == nil,
          value.result.uploads?.isEmpty != false, previous[index + 1].result.uploads?.isEmpty != false,
          value.question == previous[index + 1].question,
          value.result.attachmentTitle == previous[index + 1].result.attachmentTitle
        else { return value }
        return nil
      }
      turns = visible.map {
        let stopped = ["pending", "interrupted"].contains($0.result.status ?? "")
        return Exchange(
          id: UUID(uuidString: $0.id) ?? UUID(), question: $0.question, answer: $0.answer,
          surface: $0.result.panel, canvas: $0.result.canvas, files: $0.result.files ?? [], model: $0.result.model, draft: $0.result.draft,
          notice: nil, elapsed: $0.result.elapsed,
          attachmentTitle: $0.result.attachmentTitle,
          uploads: $0.result.uploads ?? [],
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
    if let thread, callSubmissions.contains(thread) {
      warning = "Waiting for the previous message to reach the call."
      return
    }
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
    if let call = liveVoice, call.thread == thread {
      guard call.isCurrent(in: self), call.connected, !call.reconnecting, !call.sending else {
        warning = "Wait for the call to connect."
        return
      }
      guard attachment == nil, localFiles.isEmpty, !temporary else {
        warning = "End the call to send attachments or a private message."
        return
      }
      let original = input
      let owner = account
      let id = UUID()
      callSubmissions.insert(call.thread)
      sentCount += 1
      defer {
        callSubmissions.remove(call.thread)
        if owner == account && call.startedNewThread { releaseCallThread(call.thread) }
      }
      do {
        try await call.send(q, turn: id)
      } catch {
        guard owner == account, connection == self.connection else { return }
        // The stream and receipt can race. An observed exchange is authoritative.
        let observed = withCallHistory(call.thread) { $0.contains { $0.id == id } }
        if !observed {
          warning = "Couldn’t confirm delivery. Check the call chat before sending again."
          return
        }
      }
      guard owner == account, connection == self.connection else { return }
      editor.acceptCallText(original, inBackground: thread == call.thread ? nil : call.thread)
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
    if draftFor == nil {
      payload["native_answers"] = true
      if let target, !temporary {
        payload["edits"] = edits.payload(target, history: turns)
      } else if temporary, let view = turns.compactMap(\.canvas).last {
        payload["temporary_view"] = [
          "id": view.id.uuidString.lowercased(), "source": view.source,
          "values": edits.state(view.id, thread: nil),
        ]
      }
    }
    if editor.current.dictated { payload["dictated"] = true }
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
    if let attachment { payload["attach"] = [attachment.id] }
    if let draftFor, !temporary { payload["draft_for"] = draftFor.id }
    guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
      warning = "Couldn’t prepare the question."
      return
    }
    guard let draft = editor.submit() else { return }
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
    if let target {
      chatActivity.start(id, in: target)
    }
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
        if let target {
          self.chatActivity.finish(id, in: target, completed: true,
                                   visible: self.visibleChat == target)
        }
        if target != nil { await self.refresh() }
      } catch {
        if !Task.isCancelled { self.failed(id, target, error.localizedDescription) }
      }
    }
  }
  func ask(about item: Item, draft: Bool = false) {
    if !draft
      && (temporary || (thread == nil && turns.isEmpty && attachment == nil && localFiles.isEmpty))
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
      mode = AnswerMode(rawValue: UserDefaults.standard.string(forKey: "mailRouting") ?? "") ?? .codex
      input = "Draft a reply saying "
    }
    composerFocused = true
  }
}
