import SwiftUI
import WebKit

struct LiveVoiceSheet: View {
  let connection: Connection
  let thread: String?
  let model: String?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @State private var call = VoiceCall()

  var body: some View {
    VStack(spacing: Measure.content) {
      Text("Live Codex Voice").font(TypeStyle.title)
      ScrollView {
        VStack(spacing: Measure.content) {
          Image(systemName: "waveform.circle").font(.largeTitle).foregroundStyle(Ink.accent)
            .accessibilityHidden(true)
          if let status = call.status {
            Text(status).font(TypeStyle.headline)
            if !call.words.isEmpty {
              Text(verbatim: call.words).font(TypeStyle.body).textSelection(.enabled)
            }
          } else {
            Text("Practise a language or talk about this chat.").font(TypeStyle.headline)
            Text(
              "OpenAI receives live audio and recent chat text. This uses your Pro allowance and can look up your Bok sources. Bok keeps its tool log and leaves the transcript out of chat history."
            )
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          }
        }.multilineTextAlignment(.center)
      }
      if !call.started {
        Button("Start live voice") { call.started = true }
          .buttonStyle(.borderedProminent).controlSize(.large).tint(Ink.accent)
          .foregroundStyle(Ink.canvas)
      }
      Button(call.started ? (call.ended ? "Done" : "End call") : "Cancel") {
        call.stop()
        dismiss()
      }.frame(minHeight: Measure.hit).foregroundStyle(
        call.started && !call.ended ? Ink.danger : Ink.primary)
    }
    .padding(Measure.gutter)
    .background(Ink.canvas.ignoresSafeArea())
    .background {
      if call.started && !call.ended {
        VoiceAudio(call: call).frame(width: 1, height: 1).accessibilityHidden(true)
      }
    }
    .task(id: call.offer) {
      guard let offer = call.offer else { return }
      await call.connect(connection, thread: thread, model: model, sdp: offer)
    }
    .onChange(of: phase) {
      if phase == .background {
        call.stop()
        dismiss()
      }
    }
    .onChange(of: model) {
      call.stop()
      dismiss()
    }
    .onChange(of: thread) {
      call.stop()
      dismiss()
    }
    .onChange(of: connection) {
      call.stop()
      dismiss()
    }
    .onDisappear { call.stop() }
  }
}

@MainActor @Observable private final class VoiceCall: NSObject, WKScriptMessageHandler {
  var started = false
  var ended = false
  var offer: String?
  var status: String? { problem ?? (started ? state : nil) }
  var words = ""
  private var state = "Connecting…"
  private var problem: String?
  weak var browser: WKWebView?

  func stop(_ reason: String? = nil) {
    guard !ended else { return }
    ended = true
    problem = reason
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
    case "connected": state = "Listening"
    case "failed": stop("The voice connection ended.")
    case "microphone": stop("Couldn’t start the microphone. Check access in Settings.")
    default: if value.hasPrefix("v=0") && offer == nil { offer = value }
    }
  }

  private struct Update: Decodable {
    let type: String
    let sdp, role, text: String?
  }

  func connect(_ server: Connection, thread: String?, model: String?, sdp: String) async {
    do {
      var body = ["sdp": sdp]
      body["thread"] = thread
      body["model"] = model
      let request = try server.request("voice/live", "POST", JSONEncoder().encode(body))
      let (bytes, response) = try await Connection.session.bytes(for: request)
      try server.check(response)
      for try await line in bytes.lines {
        guard !Task.isCancelled, !ended else { return }
        let update = try JSONDecoder().decode(Update.self, from: Data(line.utf8))
        switch update.type {
        case "answer":
          guard let sdp = update.sdp, let browser else { throw URLError(.badServerResponse) }
          _ = try await browser.callAsyncJavaScript(
            "await peer.setRemoteDescription({type:'answer',sdp})",
            arguments: ["sdp": sdp], in: nil, contentWorld: .page)
        case "transcript":
          state = update.role == "user" ? "You" : "Codex"
          words = update.text ?? ""
        case "lookup": state = "Looking up in Bok…"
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
