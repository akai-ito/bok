import AVFAudio
import ParallaxLogic
import SwiftUI
@preconcurrency import WebRTC

@MainActor @Observable final class VoiceCall {
  let id = UUID()
  var thread: String { transcript.thread }
  let startedNewThread: Bool
  private weak var session: Session?
  private let server: Connection
  private let model: String?
  private let account: UUID
  private var transcript: CallTranscript
  var turn: UUID? { transcript.turn }
  var partial: String { transcript.partial }
  var speaking: Bool { transcript.speaking }
  private(set) var connectedAt: Date?
  var connected: Bool { connectedAt != nil && !ending && !ended }
  private(set) var sending = false
  private(set) var muted = false
  private(set) var reconnecting = false
  private(set) var audioPaused = false
  var speaker: Bool?
  var outputName: String?
  var externalOutput = false
  #if DEBUG
    var lastOutput = "unknown"
  #endif
  private var ending = false
  private var ended = false
  var allowsAudio: Bool { !ended && !ending && !audioPaused }
  private var peer: VoicePeer?
  private var request: Task<Void, Never>?
  private var monitor: Task<Void, Never>?
  private var sync: Task<Void, Never>?
  private var version = 0
  func syncEdits(id owner: UUID, values: String) {
    version += 1
    let revision = version
    sync?.cancel()
    sync = Task { [weak self] in
      guard let self else { return }
      do {
        try await Task.sleep(for: .milliseconds(150))
        guard connected, let m = session, matches(m) else { return }
        let data = try JSONSerialization.data(withJSONObject: [
          "call": id.uuidString.lowercased(), "thread": thread, "revision": revision,
          "edits": ["id": owner.uuidString.lowercased(), "values": values],
        ])
        let request = try server.request("voice/live/values", "POST", data)
        let (_, response) = try await Connection.session.data(for: request)
        try server.check(response)
      } catch {
        if !Task.isCancelled && connected && revision == version {
          session?.warning = "Changes saved on this phone. The call couldn’t see them."
        }
      }
    }
  }
  private var confirmed: [(id: UUID, text: String)] = []

  init(in session: Session, server: Connection) {
    self.session = session
    self.server = server
    model = session.pickedModel
    account = session.account
    startedNewThread = session.thread == nil
    transcript = CallTranscript(thread: session.reserveCallThread())
  }

  var status: String {
    if ending || ended { return "Ending…" }
    if !connected { return "Connecting…" }
    if reconnecting { return "Reconnecting…" }
    if audioPaused { return "Audio paused" }
    if speaker == nil { return "Audio interrupted" }
    if muted { return "Muted" }
    if transcript.speaking { return "Speaking" }
    return "Listening"
  }

  func matches(_ m: Session) -> Bool {
    m.liveVoice === self && m.account == account && m.connection == server
  }

  func isCurrent(in m: Session) -> Bool {
    matches(m) && m.thread == thread && !m.temporary
  }

  func start() {
    request = Task { [weak self] in
      guard await AVAudioApplication.requestRecordPermission() else {
        self?.stop("Allow microphone access for Bok in Settings.")
        return
      }
      guard let self, !ended, let session, matches(session), !Task.isCancelled else { return }
      CallAudio.shared.start(self)
    }
  }

  func beginConnection() {
    guard !ending, !ended else { return }
    request = Task { await connect() }
    monitor = Task { [weak self] in
      let deadline = ContinuousClock.now + .seconds(25)
      var disconnectedAt: ContinuousClock.Instant?
      while !Task.isCancelled {
        guard let self, !ending, !ended else { return }
        let now = ContinuousClock.now
        if !connected && now > deadline {
          stop("Live voice timed out.")
          return
        }
        if let state = peer?.connectionState {
          if state == .failed || state == .closed {
            stop("Voice connection lost.")
            return
          }
          if connected && state == .disconnected {
            if disconnectedAt == nil {
              disconnectedAt = now
              reconnecting = true
              updateMicrophone()
            }
            if let disconnectedAt, now - disconnectedAt > .seconds(15) {
              stop("Voice connection lost. Your chat is still here.")
              return
            }
          } else if state == .connected, reconnecting {
            disconnectedAt = nil
            reconnecting = false
            updateMicrophone()
          }
        }
        try? await Task.sleep(for: .milliseconds(500))
      }
    }
  }

  func didConnect() {
    guard !ending, !ended, !connected else { return }
    connectedAt = Date()
    CallAudio.shared.connected(self)
  }

  private func updateMicrophone() {
    peer?.mute(ending || ended || muted || reconnecting || audioPaused)
  }

  func setMuted(_ value: Bool) {
    muted = value
    updateMicrophone()
  }

  func pauseAudio(_ paused: Bool) {
    audioPaused = paused
    updateMicrophone()
  }

  func beginEnding() {
    ending = true
    updateMicrophone()
  }

  func send(_ text: String, turn id: UUID) async throws {
    struct Receipt: Decodable { let turn: UUID }
    guard connected, !reconnecting, !sending, let m = session, isCurrent(in: m) else {
      throw Failure("The call isn’t connected.")
    }
    sending = true
    defer { sending = false }
    await sync?.value
    let body = [
      "call": self.id.uuidString.lowercased(), "thread": thread,
      "turn": id.uuidString.lowercased(), "text": text,
    ]
    var message = try server.request("voice/live/text", "POST", JSONEncoder().encode(body))
    message.timeoutInterval = 20
    let (data, response) = try await Connection.session.data(for: message)
    try server.check(response)
    guard try JSONDecoder().decode(Receipt.self, from: data).turn == id else {
      throw URLError(.badServerResponse)
    }
    guard m.account == account, m.connection == server else { return }
    // A 200 means the server stored this turn. Normally its snapshot arrives
    // first. Retain the receipt if the stream ends between these two events.
    if !m.withCallHistory(thread, { $0.contains { $0.id == id } }) {
      confirmed.append((id, text))
      if ended { preserveReceipts(in: m) }
    }
  }

  func delta(role: String, text: String, turnID: UUID? = nil) {
    guard let m = session, matches(m), !ended else { return }
    m.withCallHistory(thread) { transcript.delta(role: role, text: text, turnID: turnID, in: &$0) }
  }

  func receive(_ saved: StoredTurn, thread target: String, role: String?) throws {
    guard let m = session, matches(m), !ended else { return }
    guard let id = UUID(uuidString: saved.id), target == thread else {
      throw URLError(.badServerResponse)
    }
    confirmed.removeAll { $0.id == id }
    let exchange = Exchange(
      id: id, question: saved.question, answer: saved.answer, canvas: saved.result.canvas,
      files: saved.result.files ?? [], tools: saved.result.tools ?? [], model: saved.result.model,
      notice: saved.result.notice, stored: saved.result.status == "complete",
      interrupted: saved.result.status == "interrupted")
    // A typed correction can arrive while the user is still speaking.
    let spokenRole = saved.result.voiceInput == "liveText" && role == "user" ? nil : role
    let isNew = m.withCallHistory(thread) {
      transcript.receive(exchange, role: spokenRole, in: &$0)
    }
    if isNew { updateRecent(in: m, text: saved.question) }
  }

  private func updateRecent(in m: Session, text: String) {
    let title = m.recent.first { $0.id == thread }?.title ?? String(text.prefix(64))
    m.recent.removeAll { $0.id == thread }
    m.recent.insert(
      Item(
        id: thread, kind: "chat", title: title, body: "",
        date: Date.now.ISO8601Format(), source: "Chat"), at: 0)
  }

  private func preserveReceipts(in m: Session) {
    for (id, text) in confirmed {
      m.withCallHistory(thread) {
        $0.append(Exchange(id: id, question: text, interrupted: true))
      }
      updateRecent(in: m, text: text)
    }
    confirmed.removeAll()
  }

  func stop(_ reason: String? = nil, source: StaticString = #function) {
    guard !ended else { return }
    ended = true
    peer?.close()
    peer = nil
    request?.cancel()
    monitor?.cancel()
    sync?.cancel()
    request = nil
    monitor = nil
    CallAudio.shared.finished(self, failed: reason != nil)
    #if DEBUG
      // Keep only the latest termination path, never error text or call content.
      try? "\(source) · \(lastOutput)".write(
        to: URL.cachesDirectory.appending(path: "voice-end.txt"), atomically: true, encoding: .utf8)
    #endif
    if let m = session, m.liveVoice === self {
      m.withCallHistory(thread) { transcript.finish(in: &$0) }
      preserveReceipts(in: m)
      m.liveVoice = nil
      if startedNewThread { m.releaseCallThread(thread) }
      if let reason { m.warning = reason }
    }
  }

  private struct Update: Decodable {
    let type: String
    let sdp, role, text, thread: String?
    let turnId: UUID?
    let turn: StoredTurn?
  }

  private func connect() async {
    do {
      let peer = try VoicePeer(call: self)
      self.peer = peer
      updateMicrophone()
      let sdp = try await peer.offer()
      try Task.checkCancellation()
      var body: [String: Any] = [
        "sdp": sdp, "thread": thread, "call": id.uuidString.lowercased(), "native_answers": true,
      ]
      if let m = session {
        let history = m.withCallHistory(thread) { $0 }
        body["edits"] = m.edits.payload(thread, history: history)
      }
      body["model"] = model
      let request = try server.request(
        "voice/live", "POST", JSONSerialization.data(withJSONObject: body))
      let (bytes, response) = try await Connection.session.bytes(for: request)
      try server.check(response)
      for try await line in bytes.lines {
        guard !Task.isCancelled, !ended, let m = session, matches(m) else {
          stop(source: "account changed")
          return
        }
        let update = try JSONDecoder().decode(Update.self, from: Data(line.utf8))
        switch update.type {
        case "answer":
          guard let sdp = update.sdp else { throw URLError(.badServerResponse) }
          try await peer.answer(sdp)
        case "partial":
          if let role = update.role, let text = update.text {
            delta(role: role, text: text, turnID: update.turnId)
          }
        case "exchange":
          guard let target = update.thread, let saved = update.turn else {
            throw URLError(.badServerResponse)
          }
          try receive(saved, thread: target, role: update.role)
        case "error":
          stop(update.text, source: "server error")
          return
        default: break
        }
      }
      stop(ending ? nil : "The voice connection ended.", source: "server stream ended")
    } catch {
      let reason = connected ? "Voice connection lost." : "Couldn’t connect to live voice."
      stop(ending ? nil : (error as? Failure)?.message ?? reason, source: "connection error")
    }
  }
}
