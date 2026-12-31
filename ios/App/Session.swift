import CoreLocation
import CryptoKit
import ParallaxLogic
import SwiftUI

enum AnswerMode: String, CaseIterable {
  case codex, studio, auto

  var name: String {
    switch self {
    case .codex: "Codex"
    case .studio: "Mac Studio"
    case .auto: "Automatic"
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
  case chats, passage, settings, search, saved, mail, message, draft, train, attach,
    workout, plans
  var id: String { rawValue }
  var title: String {
    switch self {
    case .passage: "Today’s line"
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
  var canvas: LiveAnswer?
  var citations: [WebLink] = []
  var files: [ReplyFile] = []
  var tools: [Event] = []
  var model: String?
  var draft: String?
  var notice: String?
  var elapsed: Double?
  var attachmentTitle: String?
  var attachmentID: String?
  var localFiles: [DraftFile] = []
  var uploads: [ReplyFile] = []
  var stored = false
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
  var readable: String {
    answer.replacingOccurrences(
      of: #"\[([^\]\n]*)\]\(bok-upload:[a-fA-F0-9-]+\)"#, with: "$1", options: .regularExpression)
  }
  mutating func apply(_ e: Event) {
    switch e.type {
    case "steerable": steerable = true
    case "revision":
      answer = ""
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
    case "canvas": canvas = e.canvas
    case "done", "snapshot":
      steerable = false
      if let canvas = e.canvas { self.canvas = canvas }
      if e.type == "snapshot" {
        answer = e.text ?? ""
        model = e.model
      }
      if let notice = e.notice { self.notice = notice }
      files = e.files ?? []
      if let uploaded = e.uploads, !uploaded.isEmpty {
        uploads = uploaded
        localFiles = []
      }
      tools = e.tools ?? tools.filter { $0.label != "Progress" && $0.label != "Working" }
      citations = e.citations ?? []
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
  private let choices = ChatChoices()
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
  var thread: String?
  var searchTurn: UUID?
  var turns: [Exchange] = []
  var attachment: Item? { editor.current.attachment }
  var localFiles: [DraftFile] { editor.current.uploads }
  func removeFile(_ file: DraftFile) { editor.removeFile(file.id) }
  func addFiles(_ files: [DraftFile]) {
    guard editor.addFiles(files) else {
      warning = "Choose up to \(DraftFile.maxCount) nonempty files, \(DraftFile.maxMiB) MiB in total."
      return
    }
    sheet = nil
    composerFocused = true
  }
  var draftFor: Item? { editor.current.replyTo }
  func attach(_ source: Item?) { editor.attach(source) }
  var studioModel: ModelCatalogue.Choice?
  var studioProblem: String?
  private var studioRequest: Connection?
  func loadStudio() async {
    guard let c = connection, studioRequest != c else { return }
    studioRequest = c
    defer { if studioRequest == c { studioRequest = nil } }
    studioProblem = nil
    do {
      let value: ModelCatalogue.Choice = try await c.fetch("studio")
      guard c == connection, !Task.isCancelled else { return }
      studioModel = value
    } catch {
      guard c == connection, !Task.isCancelled else { return }
      studioModel = nil
      studioProblem = "Couldn’t load Studio reasoning levels."
    }
  }
  var catalogue: ModelCatalogue?
  var catalogueProblem: String?
  var pickedModel: String? {
    get { editor.model }
    set {
      editor.provider = mode.rawValue
      editor.model = newValue
      rememberSelection()
    }
  }
  var pickedEffort: String? {
    get { editor.effort }
    set {
      editor.provider = mode.rawValue
      editor.effort = newValue
      rememberSelection()
    }
  }
  var currentPurpose: String { draftFor != nil ? "draft" : "chat" }
  var modelTask: ModelTask? { catalogue?.task(currentPurpose) }
  var hasModelOverride: Bool { editor.provider != nil }

  func defaultEffort(for model: ModelCatalogue.Choice) -> String {
    modelTask?.reasoning(provider: mode.rawValue, model: pickedModel, standard: model.standard)
      ?? model.standard
  }
  var selectedModel: ModelCatalogue.Choice? {
    if mode == .studio { return studioModel }
    guard !mode.needsStudio, let catalogue else { return nil }
    return catalogue.lookup(pickedModel ?? catalogue.codexModel(for: currentPurpose))
  }
  private var loadingCatalogue: UUID?
  private(set) var changingModel = false

  func changeModel(_ task: String, change: ModelChange?) async throws {
    guard let c = connection, !changingModel else { throw Failure("Try again in a moment.") }
    changingModel = true
    loadingCatalogue = nil
    defer { changingModel = false }
    let result: ModelCatalogue = try await c.fetch(
      "models/" + task, method: change == nil ? "DELETE" : "PUT",
      json: try change.map { try JSONEncoder().encode($0) })
    guard c == connection else { return }
    catalogue = result
    catalogueProblem = nil
  }

  func loadModels() async {
    guard let c = connection, !changingModel else { return }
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
      catalogueProblem = "Couldn’t load model settings. " + error.localizedDescription
    }
  }
  var mode: AnswerMode {
    get {
      AnswerMode(rawValue: editor.provider ?? modelTask?.effective.provider ?? "") ?? .codex
    }
    set {
      editor.provider = newValue.rawValue
      rememberSelection()
    }
  }

  private var choice: ChatChoice? {
    guard let provider = editor.provider else { return nil }
    return ChatChoice(provider: provider, model: editor.model, effort: editor.effort)
  }

  private func rememberSelection() {
    if let thread, !temporary, draftFor == nil { choices[thread] = choice }
  }

  func useTaskDefault() {
    editor.provider = nil
    rememberSelection()
  }

  private func resumeEditor(_ id: String? = nil) {
    editor.resume(thread: id)
    if let id, editor.provider == nil { choices[id]?.apply(to: &editor) }
  }
  var recent: [Item] = []
  private(set) var chatActivity = ChatActivity.load() {
    didSet { if chatActivity != oldValue { chatActivity.save() } }
  }
  private var recovery: [String: Task<Void, Never>] = [:]
  var visibleChat: String? {
    didSet { if let visibleChat { chatActivity.read(visibleChat) } }
  }
  var drafts: [Item] = []
  var warning: String?
  var hasStudio = false
  var reading: [String: CGFloat] = [:]
  var opening = false
  var openFailure: String?
  private var openingItem: Item?
  var findings: [Item] = []
  var magazineOpening: [[String]] = []
  @ObservationIgnored var placePoints: [[String]: CLLocationCoordinate2D] = [:]
  var researching = false
  var researchNote = ""
  var lastRefresh = Date.distantPast
  private var refreshVersion = UUID()
  private var cached: [String: [Exchange]] = [:]
  private var order: [String] = []
  private var tasks: [UUID: Task<Void, Never>] = [:]
  private var sending: [UUID: MessageDraft<Item>] = [:]
  private var queues: [String?: FollowUps<Item>] = [:]
  var followUps: FollowUps<Item> {
    get { queues[thread] ?? FollowUps() }
    set {
      queues[thread] = newValue.isEmpty ? nil : newValue
      saveQueue(thread)
    }
  }
  private static let queueDirectory = URL.applicationSupportDirectory.appending(path: "FollowUps")
  private func queueFile(_ target: String?) -> URL? {
    guard let target, let connection else { return nil }
    let identity = [connection.address, connection.token, target].joined(separator: "\u{0}")
    let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    return Self.queueDirectory.appending(path: key)
  }
  private func saveQueue(_ target: String?) {
    guard let file = queueFile(target) else { return }
    do {
      if let data = try queues[target]?.archive(attachment: { ($0.id, $0.title) }) {
        try FileManager.default.createDirectory(at: Self.queueDirectory, withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
      } else if FileManager.default.fileExists(atPath: file.path) {
        try FileManager.default.removeItem(at: file)
      }
    } catch { warning = "Couldn’t save the queue on this iPhone." }
  }
  // Restore only after loading the server's chat, including any pending or interrupted turns.
  private func restoreQueue(_ target: String, history: [StoredTurn]) throws {
    let steers = Set(history.flatMap { $0.result.steers ?? [] }.map(\.id))
    if queues[target]?.acceptSteers(steers) == true {
      if queues[target]?.isEmpty == true { queues[target] = nil }
      saveQueue(target)
      return
    }
    guard queues[target] == nil, let file = queueFile(target),
      FileManager.default.fileExists(atPath: file.path)
    else { return }
    let seen = Set(history.compactMap { UUID(uuidString: $0.id) }).union(steers)
    let queue = try FollowUps<Item>(restoring: Data(contentsOf: file), seen: seen) { id, title in
      Item(id: id, kind: "attachment", title: title, body: "", date: "", source: "")
    }
    if !queue.isEmpty { queues[target] = queue }
    saveQueue(target)
  }
  @discardableResult
  private func finishSubmission(_ id: UUID, _ target: String?, accepted: Bool) -> Bool {
    guard queues[target]?.finishSubmission(id, accepted: accepted) == true else { return false }
    if queues[target]?.isEmpty == true { queues[target] = nil }
    saveQueue(target)
    return true
  }
  var canSteer: Bool {
    // A dedicated mail draft must finish or be reviewed before another save.
    busy && turns.last?.steerable == true && turns.last?.draftSource == nil
      && followUps.steering == nil && !followUps.paused
  }
  var account = UUID()
  var composerFocused = false
  var composerBoundary: CGFloat = 0
  var editing: Item?
  var libraryItem: Item?
  var trainingDate = Date()
  var dailyRefresh = 0
  private var selection = UUID()
  var localEdits: [String: String] = [:]
  func resetAccount() {
    liveVoice?.stop(source: "account reset")
    callSubmissions.removeAll()
    notebookLinks.clear()
    // Clear private decks left by earlier app versions when the owner resets their account.
    UserDefaults.standard.removeObject(forKey: "motJuste")
    UserDefaults.standard.removeObject(forKey: "motJusteSkips")
    for task in recovery.values { task.cancel() }
    recovery.removeAll()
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
    queues.removeAll()
    clear()
    if FileManager.default.fileExists(atPath: Self.queueDirectory.path) {
      do { try FileManager.default.removeItem(at: Self.queueDirectory) }
      catch { warning = "Couldn’t clear saved queues on this iPhone." }
    }
    cached.removeAll()
    order.removeAll()
    account = UUID()
    catalogue = nil
    catalogueProblem = nil
    loadingCatalogue = nil
    refreshVersion = UUID()
    hasStudio = false
    studioModel = nil
    studioProblem = nil
    choices.clear()
    editor = DraftBook()
    findings = []
    placePoints.removeAll()
    magazineOpening = []
    Task { await PhotoRequest.discoveryArtwork.clear() }
    UserDefaults.standard.removeObject(forKey: "discoveryMagazine")
    researching = false
    researchNote = ""
    reading.removeAll()
    lastRefresh = .distantPast
    localEdits.removeAll()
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
        if let turn = cached[key]?.last { return tasks[turn.id] == nil && queues[key] == nil }
        return true
      })
    {
      order.removeAll { $0 == evict }
      cached[evict] = nil
    }
  }
  func fresh() {
    let blank = thread == nil && turns.isEmpty && !temporary
    if blank && !editor.current.isEmpty {
      menu = false
      area = .home
      composerFocused = true
      return
    }
    clear()
    resumeEditor()
  }
  func openUpdates() async {
    guard let c=connection else{return}
    do {
      let item: Item=try await c.fetch("updates")
      guard c==connection else{return}
      if item.id == liveVoice?.thread { returnToCall(); return }
      if thread==item.id && busy { warning="Finish your current answer to reload updates."; return }
      if thread == item.id, let last = turns.last, last.disconnected {
        resume(last.id)
        return
      }
      if let last = cached[item.id]?.last, tasks[last.id] != nil || last.disconnected {
        await open(item)
        return
      }
      if thread==item.id {clear()}
      cached.removeValue(forKey:item.id)
      await open(item)
    } catch {warning=error.localizedDescription}
  }
  func clear() {
    if temporary {
      edits.clearTemporary()
      queues[nil] = nil
      if let id = turns.last?.id {
        tasks.removeValue(forKey: id)?.cancel()
        sending[id] = nil
      }
    } else if let thread, !turns.isEmpty || liveVoice?.thread == thread || callSubmissions.contains(thread) {
      if queues[thread]?.editing == true {
        queues[thread]?.editing = false
        queues[thread]?.paused = true
      }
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
    queues[target]?.paused = true
    let queued = finishSubmission(id, target, accepted: false)
    let backup = sending.removeValue(forKey: id)
    tasks[id] = nil
    if queued {
      // Until a start event, the UUID belongs to the paused queue, not the transcript.
      if turns.last?.id == id {
        turns.removeLast()
        busy = false
        warning = message
      } else if let target, cached[target]?.last?.id == id {
        cached[target]?.removeLast()
      }
      return
    }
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
    if let connection {
      Task {
        do { try await connection.stopGeneration(last) } catch {
          if self.connection == connection { warning = "Couldn’t confirm Stop with the server." }
        }
      }
    }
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
      recoverChatActivity(connection)
      drafts = home.drafts
      hasStudio = home.studio
      magazineOpening = home.shelf.opening ?? []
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
      recovery.removeValue(forKey: id)?.cancel()
      chatActivity.remove(id)
      if thread == id {
        let page = sheet
        let drawer = menu
        clear()
        resumeEditor()
        menu = drawer
        sheet = page
      }
      cached[id] = nil
      order.removeAll { $0 == id }
      reading[id] = nil
      queues[id] = nil
      saveQueue(id)
      editor.remove(thread: id)
      choices[id] = nil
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
      if let last = turns.last, last.disconnected { resume(last.id) }
      return
    }
    clear()
    let request = UUID()
    selection = request
    thread = item.id
    searchTurn = target
    openingItem = item
    resumeEditor(item.id)
    if let prior = cached.removeValue(forKey: item.id), !prior.isEmpty {
      turns = prior
      if let last = prior.last {
        busy = tasks[last.id] != nil
        if last.disconnected { resume(last.id) }
      }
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
      do { try restoreQueue(item.id, history: previous) }
      catch { warning = "Couldn’t recover this chat’s queued messages." }
      let visible = previous.enumerated().compactMap { index, value -> StoredTurn? in
        guard index + 1 < previous.count, value.answer.isEmpty, value.result.steers?.isEmpty != false,
          value.result.status == "interrupted", value.result.canvas == nil,
          value.result.uploads?.isEmpty != false, previous[index + 1].result.uploads?.isEmpty != false,
          value.question == previous[index + 1].question,
          value.result.attachmentTitle == previous[index + 1].result.attachmentTitle
        else { return value }
        return nil
      }
      turns = visible.map {
        let stopped = $0.result.status == "interrupted"
        return Exchange(
          id: UUID(uuidString: $0.id) ?? UUID(), question: $0.question, isUpdate: $0.result.update == true, updateDate: $0.date, answer: $0.answer,
          canvas: $0.result.canvas, citations: $0.result.citations ?? [],
          files: $0.result.files ?? [], tools: $0.result.tools ?? [], model: $0.result.model,
          draft: $0.result.draft,
          notice: $0.result.notice, elapsed: $0.result.elapsed,
          attachmentTitle: $0.result.attachmentTitle,
          uploads: $0.result.uploads ?? [],
          stored: UUID(uuidString: $0.id) != nil && $0.result.status == "complete",
          interrupted: stopped, steers: $0.result.steers ?? [])
      }
      if previous.last?.result.status == "pending", let id = turns.last?.id {
        resume(id)
      } else if let id = chatActivity.running[item.id], let turn = previous.first(where: {
        UUID(uuidString: $0.id) == id
      }) {
        // The transcript can arrive before the recovery stream. A late snapshot must
        // not re-mark a reply unread after the reader has already left this chat.
        recovery.removeValue(forKey: item.id)?.cancel()
        chatActivity.finish(id, in: item.id, completed: turn.result.status == "complete",
                            visible: visibleChat == item.id)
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
    if turns.last?.disconnected == true {
      warning = "Reconnect to the last answer before sending another question."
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
      question: q, attachmentTitle: attachment?.attachmentLabel, attachmentID: attachment?.id,
      draftSource: draftFor?.id)
    // The server may have saved the draft before the connection dropped.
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
          current.stored = true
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
    let target = temporary ? nil : (thread ?? UUID().uuidString.lowercased())
    start(current, draft: editor.current, target: target, history: turns, connection: connection)
  }

  func enqueue(steering: Bool) {
    guard busy, !steering || (canSteer && attachment == nil && localFiles.isEmpty) else { return }
    guard !editor.current.isTooLong else {
      warning = "Shorten the message to 12,000 characters."
      return
    }
    guard !mode.needsStudio || hasStudio else {
      warning = "This mode needs a configured Mac Studio. Choose Codex to continue."
      return
    }
    let selection = choice
    guard let draft = editor.submit() else { return }
    selection?.apply(to: &editor)
    let id = followUps.append(draft)
    if steering { steer(id) }
  }

  func resumeQueue() {
    guard !opening, openFailure == nil, let last = turns.last, !last.disconnected else { return }
    followUps.paused = false
    advance(thread)
  }

  func finishManagingQueue(_ target: String?) {
    queues[target]?.editing = false
    advance(target)
  }

  func steer(_ id: UUID) {
    guard canSteer, let connection, let turn = turns.last?.id,
      let message = followUps.beginSteer(id)
    else { return }
    let target = thread
    // The original stream keeps running. Only Stop can cancel it.
    Task {
      do {
        let accepted = try await connection.steer(message, turn: turn)
        guard self.connection == connection, self.queues[target]?.steering == id else { return }
        self.receiveSteers(accepted, turn: turn, target: target)
        self.advance(target)
      } catch {
        guard self.connection == connection, self.queues[target]?.failSteer(id) == true else { return }
        if self.thread == target {
          self.warning = "Couldn’t confirm steering. Your message is paused in the queue."
        }
      }
    }
  }

  private func receiveSteers(_ messages: [SteerMessage], turn: UUID, target: String?) {
    guard !messages.isEmpty else { return }
    if let index = turns.firstIndex(where: { $0.id == turn }) {
      turns[index].include(messages)
    } else if let target, let index = cached[target]?.firstIndex(where: { $0.id == turn }) {
      cached[target]?[index].include(messages)
    }
    sending[turn] = nil
    if queues[target]?.acceptSteers(Set(messages.map(\.id))) == true {
      if queues[target]?.isEmpty == true { queues[target] = nil }
      saveQueue(target)
    }
  }

  private func advance(_ target: String?) {
    guard let connection, let pending = queues[target]?.next else { return }
    let history = thread == target ? turns : target.flatMap { cached[$0] } ?? []
    guard let last = history.last, tasks[last.id] == nil, !last.disconnected,
      pending.draft.temporary == (target == nil)
    else { return }
    let current = Exchange(
      id: pending.id,
      question: pending.draft.question,
      attachmentTitle: pending.draft.attachment?.attachmentLabel,
      attachmentID: pending.draft.attachment?.id)
    start(
      current, draft: pending.draft, target: target, history: history, connection: connection,
      pending: pending)
  }

  private func start(
    _ current: Exchange, draft: MessageDraft<Item>, target: String?, history: [Exchange],
    connection: Connection, pending: FollowUps<Item>.Entry? = nil
  ) {
    let id = current.id
    let q = current.question
    var current = current
    current.localFiles = draft.uploads
    let mode = draft.provider.flatMap(AnswerMode.init(rawValue:))
    var payload: [String: Any] = [
      "turn": id.uuidString, "question": q, "temporary": draft.temporary,
    ]
    if let mode { payload["mode"] = mode.rawValue }
    if !draft.isReply {
      payload["native_answers"] = true
      if let target, !draft.temporary {
        payload["edits"] = edits.payload(target, history: history)
      } else if draft.temporary {
        payload["temporary_view"] = edits.payload(nil, history: history)
      }
    }
    if draft.temporary {
      payload["previous"] = history.filter { !$0.interrupted }.suffix(6).map {
        [
          "question": String($0.fullQuestion.unicodeScalars.suffix(12000)),
          "answer": String($0.answer.unicodeScalars.prefix(32000)),
        ]
      }
    } else if let target {
      payload["thread"] = target
    }
    if mode != .auto {
      if mode == .codex, let model = draft.model { payload["model"] = model }
      if let effort = draft.effort {
        let key = draft.isReply ? "draft" : "chat"
        let model =
          mode == .studio ? studioModel : catalogue?.lookup(draft.model ?? catalogue?.codexModel(for: key))
        guard let model, model.efforts.contains(effort) else {
          queues[target]?.paused = true
          warning = "Check the reasoning effort for the selected model."
          return
        }
        if mode == .codex { payload["model"] = model.id }
        payload["effort"] = effort
      }
    }
    if let source = current.attachmentID { payload["attach"] = [source] }
    if let source = draft.replyTo { payload["draft_for"] = source.id }
    guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
      queues[target]?.paused = true
      warning = "Couldn’t prepare the question."
      return
    }
    if let pending {
      queues[target]?.beginSubmission(pending.id)
    } else {
      let selected = choice
      guard editor.submit() != nil else { return }
      if !draft.isReply {
        selected?.apply(to: &editor)
        if let target { choices[target] = selected }
      }
      thread = target
      area = .home
    }
    if pending == nil { sending[id] = draft }
    if target == thread {
      sentCount += 1
      // A retry replaces even a partially rendered failed turn.
      if pending == nil, let prior = turns.last, prior.interrupted, prior.steers.isEmpty,
        prior.question == q, prior.attachmentTitle == current.attachmentTitle,
        prior.uploads.isEmpty, prior.localFiles.map(\.id) == current.localFiles.map(\.id)
      {
        turns.removeLast()
      }
      turns.append(current)
      busy = true
      warning = nil
    } else if let target {
      cached[target] = history + [current]
    }
    if let target {
      let title =
        recent.first(where: { $0.id == target })?.title
        ?? String((history.first?.question ?? q).prefix(160))
      recent.removeAll { $0.id == target }
      recent.insert(
        Item(
          id: target, kind: "chat", title: title, body: "",
          date: Date.now.ISO8601Format(), source: "Chat"), at: 0)
    }
    listen(connection, id: id, target: target, data: data, files: draft.uploads)
  }

  func resume(_ id: UUID) {
    guard let connection, let thread, turns.last?.id == id, tasks[id] == nil else { return }
    busy = true
    turns[turns.count - 1].steerable = false
    turns[turns.count - 1].replay += 1
    turns[turns.count - 1].answer = ""
    turns[turns.count - 1].tools = []
    turns[turns.count - 1].canvas = nil
    turns[turns.count - 1].disconnected = false
    turns[turns.count - 1].interrupted = false
    turns[turns.count - 1].notice = "Reconnecting…"
    listen(connection, id: id, target: thread, data: nil)
  }

  private func update(_ id: UUID, _ target: String?, change: (inout Exchange) -> Void) {
    if turns.last?.id == id {
      change(&turns[turns.count - 1])
    } else if let target, var history = cached[target], history.last?.id == id {
      change(&history[history.count - 1])
      cached[target] = history
    }
  }

  // After relaunch, observe only the turns this phone left running. This GET never
  // submits a question. Opening a pending chat hands replay back to its full listener.
  private func recoverChatActivity(_ connection: Connection) {
    for (target, id) in chatActivity.running where tasks[id] == nil && recovery[target] == nil {
      if target == thread, turns.last?.id == id, turns.last?.disconnected == true {
        resume(id)
        continue
      }
      recovery[target] = Task { [weak self] in
        let completed: Bool
        do {
          try await connection.stream(nil, id: id, saved: true, reconnecting: { _ in },
                                      receive: { _ in })
          completed = true
        } catch is LostStream {
          if !Task.isCancelled { self?.recovery[target] = nil }
          return
        } catch {
          completed = false
        }
        guard !Task.isCancelled, let self, self.connection == connection else { return }
        self.recovery[target] = nil
        self.chatActivity.finish(id, in: target, completed: completed,
                                 visible: self.visibleChat == target)
      }
    }
  }

  private func listen(
    _ connection: Connection, id: UUID, target: String?, data: Data?,
    files: [DraftFile] = []
  ) {
    if let target {
      recovery.removeValue(forKey: target)?.cancel()
      chatActivity.start(id, in: target)
    }
    tasks[id] = Task {
      do {
        try await connection.stream(
          data, id: id, saved: target != nil, files: files,
          reconnecting: { [weak self = self] waiting in
            guard let self, self.tasks[id] != nil else { return }
            self.update(id, target) { turn in
              turn.notice = waiting ? "Reconnecting…" : nil
            }
          }
        ) { [weak self = self] event in
          guard let self, self.tasks[id] != nil else { return }
          if event.type == "start" || event.type == "snapshot" {
            self.finishSubmission(id, target, accepted: true)
          }
          if let messages = event.steers {
            self.receiveSteers(messages, turn: id, target: target)
          }
          self.update(id, target) { turn in
            turn.apply(event)
            if target != nil && (event.type == "done" || event.type == "snapshot") {
              turn.stored = true
            }
          }
        }
        guard !Task.isCancelled else { return }
        self.finishSubmission(id, target, accepted: true)
        self.tasks[id] = nil
        self.sending[id] = nil
        if self.turns.last?.id == id { self.busy = false }
        if let target {
          self.chatActivity.finish(id, in: target, completed: true,
                                   visible: self.visibleChat == target)
        }
        self.advance(target)
        if target != nil { await self.refresh() }
      } catch is LostStream {
        guard !Task.isCancelled else { return }
        self.tasks[id] = nil
        self.sending[id] = nil
        if self.turns.last?.id == id { self.busy = false }
        self.update(id, target) {
          $0.disconnected = true
          $0.notice = "Connection lost. The server may still be answering."
        }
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
      input = "Draft a reply saying "
    }
    composerFocused = true
  }
}
