import SwiftUI
import WebKit

struct LiveVoiceBar: View {
  let call: VoiceCall
  @Environment(Session.self) private var m
  @Environment(\.scenePhase) private var phase

  var body: some View {
    HStack(spacing: Measure.gap) {
      Button {
        call.toggleMute()
      } label: {
        Image(systemName: call.muted ? "mic.slash.fill" : "mic.fill")
          .glyph(Measure.glyph).foregroundStyle(call.muted ? Ink.secondary : Ink.accent)
          .frame(width: Measure.hit, height: Measure.hit)
      }.accessibilityLabel(call.muted ? "Unmute" : "Mute").disabled(!call.connected)
      VStack(alignment: .leading, spacing: Measure.tight) {
        Text("Live Codex Voice").font(TypeStyle.cardTitle)
        Text(verbatim: call.status).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          .lineLimit(2).truncationMode(.head)
      }.frame(maxWidth: .infinity, alignment: .leading)
      Button {
        call.stop()
      } label: {
        Image(systemName: "phone.down.fill").glyph(Measure.glyph)
          .foregroundStyle(Ink.danger).frame(width: Measure.hit, height: Measure.hit)
      }.accessibilityLabel("End call")
    }.padding(Measure.gap).glass(23)
      .background { VoiceAudio(call: call).frame(width: 1, height: 1).accessibilityHidden(true) }
      .task(id: call.offer) {
        if let sdp = call.offer { await call.connect(sdp: sdp) }
      }
      .onChange(of: phase) { if phase == .background { call.stop() } }
      .onChange(of: call.matches(m)) { if !call.matches(m) { call.stop() } }
      .onDisappear { call.stop() }
  }
}

@MainActor @Observable final class VoiceCall: NSObject, WKScriptMessageHandler {
  private weak var session: Session?
  private let server: Connection
  private let model: String?
  private let account: UUID
  private var thread: String?
  private(set) var turn: UUID?
  private(set) var offer: String?
  private(set) var connected = false
  private(set) var muted = false
  private var ended = false
  private var partial = ""
  private var liveAnswer = ""
  weak var browser: WKWebView?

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

  func toggleMute() {
    guard connected, let browser else { return }
    muted.toggle()
    browser.evaluateJavaScript("mic.getAudioTracks()[0].enabled = " + (muted ? "false" : "true")) {
      [weak self] _, error in
      if error != nil { self?.stop("Couldn’t change microphone state. Call ended.") }
    }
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
      m.turns[m.turns.count - 1].notice = "Interrupted"
    }
  }

  func stop(_ reason: String? = nil) {
    guard !ended else { return }
    ended = true
    if let m = session, m.liveVoice === self {
      markUnanswered(in: m)
      m.liveVoice = nil
      if let reason { m.warning = reason }
    }
    offer = nil
    browser?.configuration.userContentController.removeScriptMessageHandler(forName: "voice")
    browser?.evaluateJavaScript("hangUp()", completionHandler: nil)
    browser?.setMicrophoneCaptureState(.none, completionHandler: nil)
  }

  func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard !ended, message.frameInfo.isMainFrame, let value = message.body as? String else { return }
    switch value {
    case "connected": connected = true
    case "failed": stop("The voice connection ended.")
    case "microphone": stop("Couldn’t start the microphone. Check access in Settings.")
    default: if value.hasPrefix("v=0") && offer == nil { offer = value }
    }
  }

  private struct Update: Decodable {
    let type: String
    let sdp, role, text, thread: String?
    let turn: StoredTurn?
  }

  func connect(sdp: String) async {
    do {
      var body = ["sdp": sdp]
      body["thread"] = thread
      body["model"] = model
      let request = try server.request("voice/live", "POST", JSONEncoder().encode(body))
      let (bytes, response) = try await Connection.session.bytes(for: request)
      try server.check(response)
      for try await line in bytes.lines {
        guard !Task.isCancelled, !ended, let m = session, matches(m) else {
          stop()
          return
        }
        let update = try JSONDecoder().decode(Update.self, from: Data(line.utf8))
        switch update.type {
        case "answer":
          guard let sdp = update.sdp, let browser else { throw URLError(.badServerResponse) }
          _ = try await browser.callAsyncJavaScript(
            "await peer.setRemoteDescription({type:'answer',sdp})",
            arguments: ["sdp": sdp], in: nil, contentWorld: .page)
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
          stop(update.text)
          return
        default: break
        }
      }
      stop("Call ended.")
    } catch {
      stop((error as? Failure)?.message ?? "Couldn’t connect to live voice.")
    }
  }
}

private struct VoiceAudio: UIViewRepresentable {
  let call: VoiceCall

  func makeUIView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.allowsInlineMediaPlayback = true
    config.mediaTypesRequiringUserActionForPlayback = []
    config.userContentController.add(call, name: "voice")
    let view = WKWebView(frame: .zero, configuration: config)
    call.browser = view
    view.loadHTMLString(Self.page, baseURL: Bundle.main.bundleURL)
    return view
  }

  func updateUIView(_ view: WKWebView, context: Context) {}

  // Only the audio peer lives in WebKit. The Bok access key never enters this page.
  static let page = """
    <audio id="reply" autoplay playsinline></audio>
    <script>
    const send = value => webkit.messageHandlers.voice.postMessage(value);
    window.onerror = () => send('failed');
    const peer = new RTCPeerConnection();
    const events = peer.createDataChannel('oai-events');
    const reply = document.querySelector('audio');
    let mic;
    const timeout = setTimeout(() => send('failed'), 25000);
    function hangUp() {
      clearTimeout(timeout);
      mic?.getTracks().forEach(track => track.stop());
      peer.close();
      reply.srcObject = null;
    }
    peer.ontrack = e => {
      reply.srcObject = e.streams[0];
      reply.play().catch(() => send('failed'));
    };
    peer.onconnectionstatechange = () => {
      if (['failed','disconnected'].includes(peer.connectionState)) send('failed');
    };
    events.onopen = () => { clearTimeout(timeout); send('connected'); };
    events.onclose = () => send('failed');
    (async () => {
      mic = await navigator.mediaDevices.getUserMedia({audio:true});
      if (peer.signalingState === 'closed') return hangUp();
      const track = mic.getAudioTracks()[0];
      track.onended = () => send('failed');
      peer.addTrack(track,mic);
      await peer.setLocalDescription(await peer.createOffer());
      send(peer.localDescription.sdp);
    })().catch(() => send(mic ? 'failed' : 'microphone'));
    </script>
    """
}
