import AVFAudio
import SwiftUI

@MainActor @Observable final class VoiceCall {
  let id = UUID()
  private weak var session: Session?
  private let server: Connection
  private let model: String?
  private let account: UUID
  private var thread: String?
  private(set) var turn: UUID?
  private(set) var connected = false
  private(set) var muted = false
  var speaker: Bool?
  #if DEBUG
    var lastOutput = "unknown"
  #endif
  private var ended = false
  private var partial = ""
  private var liveAnswer = ""
  private var peer: VoicePeer?
  private var request: Task<Void, Never>?
  private var monitor: Task<Void, Never>?
  private(set) var level = 0.0
  private(set) var connectedAt: Date?
  var speaking: Bool { !liveAnswer.isEmpty }

  init(in session: Session, server: Connection) {
    self.session = session
    self.server = server
    model = session.pickedModel
    account = session.account
    thread = session.thread
  }

  var status: String {
    if !connected { return "Connecting…" }
    if muted { return "Muted" }
    if !partial.isEmpty { return partial }
    if !liveAnswer.isEmpty { return "Speaking" }
    return "Listening"
  }

  func matches(_ m: Session) -> Bool {
    m.liveVoice === self && m.account == account && m.connection == server && m.thread == thread
      && m.area == .home && !m.menu && m.sheet == nil && !m.temporary && !m.busy
      && !m.opening && m.mode == .codex && m.pickedModel == model && m.input.isEmpty
      && m.attachment == nil && m.staged == nil && m.localFiles.isEmpty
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
    guard !ended else { return }
    request = Task { await connect() }
    monitor = Task { [weak self] in
      let deadline = ContinuousClock.now + .seconds(25)
      while !Task.isCancelled {
        if self?.connected != true && ContinuousClock.now > deadline {
          self?.stop("Live voice timed out.")
          return
        }
        let visible = UIApplication.shared.applicationState == .active
        self?.peer?.sample(visible: visible)
        try? await Task.sleep(for: visible ? .milliseconds(100) : .seconds(2))
      }
    }
  }

  func didConnect() {
    guard !ended, !connected else { return }
    connected = true
    connectedAt = Date()
    CallAudio.shared.connected(self)
  }

  func levels(input: Double, output: Double) {
    let volume = min(1, sqrt(max(muted ? 0 : input, output)) * 2.2)
    level = max(volume, level * 0.72)
  }

  func setMuted(_ value: Bool) {
    muted = value
    peer?.mute(value)
  }

  private func show(_ saved: StoredTurn, thread target: String, in m: Session) throws {
    guard let id = UUID(uuidString: saved.id), thread == nil || target == thread else {
      throw URLError(.badServerResponse)
    }
    if thread == nil {
      thread = target
      m.thread = target
      m.showingSuggestions = false
    }
    var exchange = Exchange(
      id: id, question: saved.question, answer: saved.answer,
      files: saved.result.files ?? [], tools: saved.result.tools ?? [], model: saved.result.model)
    if turn != nil && turn != id {
      markUnanswered(in: m)
      liveAnswer = ""
    }
    if !liveAnswer.isEmpty {
      exchange.answer += (exchange.answer.isEmpty ? "" : "\n\n") + liveAnswer
    }
    if turn == id, m.turns.last?.id == id {
      m.turns[m.turns.count - 1] = exchange
    } else {
      turn = id
      m.turns.append(exchange)
      let title = m.recent.first { $0.id == target }?.title ?? String(saved.question.prefix(64))
      m.recent.removeAll { $0.id == target }
      m.recent.insert(
        Item(
          id: target, kind: "chat", title: title, body: "",
          date: Date.now.ISO8601Format(), source: "Chat"), at: 0)
    }
  }

  private func markUnanswered(in m: Session) {
    if let turn, m.turns.last?.id == turn,
      m.turns.last?.answer.isEmpty == true || !liveAnswer.isEmpty
    {
      m.turns[m.turns.count - 1].interrupted = true
    }
  }

  func stop(_ reason: String? = nil, source: StaticString = #function) {
    guard !ended else { return }
    ended = true
    #if DEBUG
      // Keep only the latest termination path, never error text or call content.
      try? "\(source) · \(lastOutput)".write(
        to: URL.cachesDirectory.appending(path: "voice-end.txt"), atomically: true, encoding: .utf8)
    #endif
    if let m = session, m.liveVoice === self {
      markUnanswered(in: m)
      m.liveVoice = nil
      if let reason { m.warning = reason }
    }
    request?.cancel()
    monitor?.cancel()
    request = nil
    monitor = nil
    peer?.close()
    peer = nil
    CallAudio.shared.finished(self, failed: reason != nil)
  }

  private struct Update: Decodable {
    let type: String
    let sdp, role, text, thread: String?
    let turn: StoredTurn?
  }

  private func connect() async {
    do {
      let peer = try VoicePeer(call: self)
      self.peer = peer
      let sdp = try await peer.offer()
      try Task.checkCancellation()
      var body = ["sdp": sdp]
      body["thread"] = thread
      body["model"] = model
      let request = try server.request("voice/live", "POST", JSONEncoder().encode(body))
      let (bytes, response) = try await Connection.session.bytes(for: request)
      try server.check(response)
      for try await line in bytes.lines {
        guard !Task.isCancelled, !ended, let m = session, matches(m) else {
          stop(source: "chat changed")
          return
        }
        let update = try JSONDecoder().decode(Update.self, from: Data(line.utf8))
        switch update.type {
        case "answer":
          guard let sdp = update.sdp else { throw URLError(.badServerResponse) }
          try await peer.answer(sdp)
        case "partial":
          if update.role == "assistant", let delta = update.text {
            if let turn, m.turns.last?.id == turn {
              let i = m.turns.count - 1
              if liveAnswer.isEmpty && !m.turns[i].answer.isEmpty { m.turns[i].answer += "\n\n" }
              m.turns[i].answer += delta
            }
            liveAnswer += delta
          } else if update.role == "user" {
            partial = String((partial + (update.text ?? "")).suffix(160))
          }
        case "exchange":
          guard let target = update.thread, let saved = update.turn else {
            throw URLError(.badServerResponse)
          }
          if update.role == "user" { partial = "" }
          if update.role == "assistant" { liveAnswer = "" }
          try show(saved, thread: target, in: m)
        case "error":
          stop(update.text, source: "server error")
          return
        default: break
        }
      }
      stop(source: "server stream ended")
    } catch {
      stop((error as? Failure)?.message ?? "Couldn’t connect to live voice.", source: "connection error")
    }
  }
}

struct LiveVoiceBar: View {
  let call: VoiceCall
  @Environment(Session.self) private var m
  @Environment(\.reducedMotion) private var reduce

  var body: some View {
    HStack(spacing: Measure.inset) {
      Button {
        CallAudio.shared.mute(call)
      } label: {
        Image(systemName: call.muted ? "mic.slash.fill" : "mic.fill")
          .glyph().foregroundStyle(call.muted ? Ink.canvas : Ink.primary)
          .frame(width: Measure.hit, height: Measure.hit)
          .background(call.muted ? Ink.primary : Ink.quietControl, in: Circle())
          .contentTransition(.symbolEffect(.replace))
      }.accessibilityLabel(call.muted ? "Unmute" : "Mute").disabled(!call.connected)
      Button {
        do { try CallAudio.shared.toggleSpeaker(call) }
        catch { m.warning = "Couldn’t switch call audio." }
      } label: {
        Image(systemName: call.speaker == true ? "speaker.wave.3.fill" : "speaker.wave.1.fill")
          .glyph().foregroundStyle(call.speaker == true ? Ink.canvas : Ink.primary)
          .frame(width: Measure.hit, height: Measure.hit)
          .background(call.speaker == true ? Ink.primary : Ink.quietControl, in: Circle())
          .contentTransition(.symbolEffect(.replace))
      }
      .accessibilityLabel("Speaker")
      .accessibilityValue(call.speaker == true ? "On" : "Off")
      .disabled(call.speaker == nil)
      VStack(spacing: Measure.tight) {
        if m.turns.isEmpty {
          Text("Live Codex Voice").font(TypeStyle.cardTitle)
          if let date = call.connectedAt {
            Text(date, style: .timer).font(TypeStyle.caption).monospacedDigit()
              .multilineTextAlignment(.center).foregroundStyle(Ink.secondary)
          }
        } else {
          VoiceRibbon(call: call, compact: true).frame(height: 30)
          Text(verbatim: call.status).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            .lineLimit(2).truncationMode(.head)
        }
      }.frame(maxWidth: .infinity)
      Button {
        CallAudio.shared.end(call)
      } label: {
        Image(systemName: "phone.down.fill").glyph(20).foregroundStyle(Ink.canvas)
          .frame(width: Measure.hit, height: Measure.hit)
          .background(Ink.danger, in: Circle())
      }.accessibilityLabel("End call")
    }
    .padding(Measure.inset).glass(34)
    .animation(Rhythm.change(reduce), value: m.turns.isEmpty)
    .sensoryFeedback(Feedback.selection, trigger: call.muted)
  }
}

struct VoiceStage: View {
  let call: VoiceCall
  @Environment(\.reducedMotion) private var reduce
  var body: some View {
    VStack(spacing: Measure.content) {
      VoiceRibbon(call: call, compact: false)
        .aspectRatio(1.45, contentMode: .fit)
      Text(verbatim: call.status)
        .font(TypeStyle.title).foregroundStyle(Ink.primary)
        .multilineTextAlignment(.center).lineLimit(4).truncationMode(.head)
        .padding(.horizontal, Measure.gutter).contentTransition(.opacity)
        .animation(Rhythm.change(reduce), value: call.muted)
    }.padding(.vertical, 60)
  }
}

private struct VoiceRibbon: View {
  let call: VoiceCall
  let compact: Bool
  @Environment(\.reducedMotion) private var reduce

  var body: some View {
    let still = reduce || call.muted
    let energy = still ? 0 : call.level
    let speaking = call.speaking
    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still)) { tick in
      Canvas { context, size in
        let time = still ? 0.6 : tick.date.timeIntervalSinceReferenceDate
        Self.draw(&context, size, time, energy, speaking, compact)
      }
    }
    .saturation(call.muted ? 0 : 1)
    .opacity(call.muted ? 0.42 : call.connected ? 1 : 0.58)
    .animation(Rhythm.unfold(reduce), value: call.muted)
    .animation(Rhythm.unfold(reduce), value: call.connected)
    .allowsHitTesting(false).accessibilityHidden(true)
  }

  private static func draw(
    _ context: inout GraphicsContext, _ size: CGSize, _ time: Double,
    _ energy: Double, _ speaking: Bool, _ compact: Bool
  ) {
    let w = size.width
    let h = size.height
    let center = CGPoint(x: w / 2, y: h / 2)
    let cool = Ink.Data.water
    let violet = Ink.Data.strength
    let warm = Ink.Data.cycling
    let glow = speaking ? violet : cool
    let tint = Gradient(colors: [.clear, cool, speaking ? warm : Ink.primary, violet, warm, .clear])
    let light = GraphicsContext.Shading.linearGradient(
      tint, startPoint: .zero, endPoint: CGPoint(x: w, y: 0))
    let beat = time * 1.45
    let depth = (compact ? 0.31 : 0.21) + 0.14 * energy + 0.025 * sin(beat)
    if !compact {
      context.fill(
        Path(ellipseIn: CGRect(origin: .zero, size: size)),
        with: .radialGradient(
          Gradient(colors: [glow.opacity(0.13 + 0.1 * energy), .clear]),
          center: center, startRadius: 0, endRadius: h * 0.5))
    }
    let lines = compact ? 10 : 34
    let samples = compact ? 64 : 130
    context.blendMode = .plusLighter
    for strand in 0...lines {
      let u = Double(strand) / Double(lines)
      let edge = strand == 0 || strand == lines
      var path = Path()
      for i in 0...samples {
        let x = Double(i) / Double(samples)
        let envelope = sin(.pi * x)
        let phase = x * 8 + 2.8 * u
        let twist = sin(phase + beat) * (0.63 + 0.24 * sin(beat * 0.6 + x * 7))
        let fold = cos(x * 14 - beat * 0.72 - u * 3.2) * 0.31
        let flutter = energy * sin(22 * x + beat * 2.5 + u * 2) * 0.15
        let y = h * (0.5 + depth * envelope * envelope * (twist + fold + flutter))
        let point = CGPoint(x: x * w, y: y)
        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
      }
      var line = context
      line.opacity = edge ? 0.88 : (compact ? 0.28 : 0.20) + 0.08 * cos(u * 9 + beat)
      line.stroke(path, with: light, lineWidth: edge ? 1.25 : 0.65)
      if edge && !compact {
        line.addFilter(.blur(radius: 9))
        line.opacity = 0.32
        line.stroke(path, with: light, lineWidth: 8)
      }
    }
  }
}
