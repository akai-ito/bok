import SwiftUI

/// A call uses the chat's Codex connection. Dictation has its own Studio microphone.
struct CallLauncher: View {
  var compact: Bool
  @Environment(Session.self) private var m
  @AppStorage("liveCodexDisclosure") private var informed = false
  @State private var explaining = false

  private var available: Bool {
    m.connection != nil && m.liveVoice == nil && m.mode == .codex && !m.temporary
      && m.draftFor == nil && !m.busy && m.followUps.isEmpty && m.turns.last?.disconnected != true
      && !m.opening && m.openFailure == nil && m.attachment == nil && m.localFiles.isEmpty
  }

  var body: some View {
    if available {
      StartCallButton(compact: compact) {
        if informed { start() } else { explaining = true }
      }
      .accessibilityHint("Live audio goes to OpenAI. Keep typing in this chat.")
      .alert("Call Bok with OpenAI?", isPresented: $explaining) {
        Button("Cancel", role: .cancel) {}
        Button("Start call") { start() }
      } message: {
        Text(
          "Live audio goes to OpenAI. Bok uses your chat permissions and saves the transcript here. The microphone stays on as you move around Bok until you mute or end the call."
        )
      }
    }
  }

  private func start() {
    guard available, let server = m.connection, m.area == .home, !m.menu, m.sheet == nil,
      UIApplication.shared.applicationState == .active
    else { return }
    informed = true
    let call = VoiceCall(in: m, server: server)
    m.liveVoice = call
    call.start()
  }
}

struct LiveVoiceBar: View {
  let call: VoiceCall
  var returnFromSheet: (() -> Void)?
  @Environment(Session.self) private var m

  private var here: Bool {
    call.isCurrent(in: m) && m.area == .home && !m.menu && m.sheet == nil && returnFromSheet == nil
  }

  var body: some View {
    CallControls(
      status: call.status, connectedAt: call.connectedAt, muted: call.muted,
      canMute: call.connected && !call.audioPaused, speaker: call.connected ? call.speaker : nil,
      output: call.outputName, externalOutput: call.externalOutput, audioPaused: call.audioPaused,
      mute: { CallAudio.shared.mute(call) }, returnToCall: returnAction,
      route: { toggleRoute() }, end: { CallAudio.shared.end(call) })
  }

  private var returnAction: (() -> Void)? {
    if here { return nil }
    return {
      returnFromSheet?()
      m.returnToCall()
    }
  }

  private func toggleRoute() {
    do { try CallAudio.shared.toggleSpeaker(call) }
    catch { m.warning = "Couldn’t switch call audio." }
  }
}

extension View {
  /// Reserve space above full-screen content and presented sheets without covering their controls.
  func callInset(_ call: VoiceCall?, dismiss: (() -> Void)? = nil) -> some View {
    safeAreaInset(edge: .top, spacing: 0) {
      if let call {
        LiveVoiceBar(call: call, returnFromSheet: dismiss)
          .padding(.top, Measure.gap).padding(.bottom, Measure.tight)
          .frame(maxWidth: .infinity).controlBackdrop(top: true)
      }
    }
  }
}

struct DictationButton: View {
  @Environment(Session.self) private var m
  @Environment(\.scenePhase) private var phase
  @State private var recording: Origin?
  @AppStorage("refineDictation") private var review = false
  @State private var reviewing: Transcript?

  private struct Transcript: Identifiable {
    let id = UUID()
    let text: String
    let refine: Bool
  }

  private struct Origin: Identifiable {
    let id = UUID()
    let account: UUID
    let thread: String?
    let temporary: Bool
    let sent: Int
  }

  private var available: Bool {
    m.liveVoice == nil && m.connection != nil && !m.busy && m.input.isEmpty
      && m.attachment == nil && m.localFiles.isEmpty && m.followUps.isEmpty
      && !m.opening && m.openFailure == nil && m.turns.last?.disconnected != true
      && m.area == .home && !m.menu && m.sheet == nil
  }

  var body: some View {
    if available {
      Button {
        guard available, phase == .active else { return }
        m.composerFocused = false
        recording = Origin(
          account: m.account, thread: m.thread, temporary: m.temporary, sent: m.sentCount)
      } label: {
        Image(systemName: "mic").glyph(19).frame(width: Measure.hit, height: Measure.hit)
      }.accessibilityLabel("Dictate").accessibilityHint("Transcribe on your Mac Studio.")
        .sheet(item: $recording, onDismiss: { reviewing = nil }) { origin in
          StudioCapture(
            onFinish: { text in
              if review {
                reviewing = Transcript(text: text, refine: true)
              } else {
                accept(text, send: true, from: origin)
              }
            },
            onEdit: { reviewing = Transcript(text: $0, refine: false) },
            onCancel: { recording = nil }, chat: true, review: review
          )
          .padding(Measure.inset)
          .onChange(of: m.thread) { recording = nil }
          .onChange(of: m.account) { recording = nil }
          .onChange(of: m.connection) { recording = nil }
          .presentationDetents([.medium, .large])
          .presentationDragIndicator(.visible)
          .sheet(item: $reviewing) { value in
            PromptReview(original: value.text, autoReview: value.refine) { text, send in
              reviewing = nil
              accept(text, send: send, from: origin)
            }
          }
        }
    }
  }

  private func accept(_ text: String, send: Bool, from origin: Origin) {
    guard recording?.id == origin.id else { return }
    recording = nil
    let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !question.isEmpty, available, origin.account == m.account, origin.thread == m.thread,
      origin.temporary == m.temporary, origin.sent == m.sentCount
    else { return }
    m.acceptDictation(question)
    if send && phase == .active {
      Task {
        guard origin.account == m.account, origin.thread == m.thread, origin.temporary == m.temporary,
          origin.sent == m.sentCount, m.input == question, m.liveVoice == nil, phase == .active,
          m.area == .home, !m.menu, m.sheet == nil, m.attachment == nil, m.localFiles.isEmpty
        else { return }
        await m.send()
      }
    } else {
      m.composerFocused = phase == .active
    }
  }
}

struct ReadReply: View {
  let turn: Exchange
  @Environment(Session.self) private var m
  @Environment(\.scenePhase) private var phase
  @State private var reading: Reading?

  private struct Reading: Identifiable {
    let id: UUID
    let text: String
  }

  var body: some View {
    Button {
      guard phase == .active, m.liveVoice == nil else { return }
      let speech = SpokenAnswer.prose(turn.answer)
      guard !speech.isEmpty else {
        m.warning = "There’s no prose to read in this reply."
        return
      }
      reading = Reading(id: turn.id, text: speech)
    } label: {
      Image(systemName: "speaker.wave.2").frame(width: Measure.hit, height: Measure.hit)
    }
    .accessibilityLabel("Read aloud")
    .disabled(m.liveVoice != nil)
    .sheet(item: $reading) { item in
      StudioReader(text: item.text, onClose: { reading = nil })
        .padding(Measure.gutter)
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
    .onChange(
      of: reading != nil && (phase != .active || m.area != .home || m.sheet != nil || m.menu || m.liveVoice != nil)
    ) {
      _, hidden in if hidden { reading = nil }
    }
    .onChange(of: m.thread) { reading = nil }
    .onChange(of: m.connection) { reading = nil }
  }
}

private enum SpokenAnswer {
  /// Markdown's block and inline metadata keep code, tables and image descriptions
  /// out of speech without stripping meaningful link labels from sentences.
  static func prose(_ source: String) -> String {
    guard let document = try? AttributedString(markdown: source) else { return "" }
    var text = ""
    var previous: Int?
    var references = false
    for run in document.runs {
      let block = run.presentationIntent?.components.first
      switch block?.kind {
      case .codeBlock, .tableCell: continue
      default: break
      }
      guard run.imageURL == nil else { continue }
      let span = String(document[run.range].characters)
      let label = span.trimmingCharacters(in: .whitespacesAndNewlines)
      if ["sources", "sources:", "references", "references:"].contains(label.lowercased()) {
        references = true
        continue
      }
      if let link = run.link,
        references || link.scheme == "bok-item" || link.scheme == "bok-upload"
          || span == link.absoluteString || span.allSatisfy(\.isNumber)
      {
        continue
      }
      if span.contains(where: \.isLetter) { references = false }
      if block?.identity != previous || run.inlinePresentationIntent?.contains(.softBreak) == true {
        text.append("\n")
      }
      previous = block?.identity
      text.append(span)
    }
    return
      text
      .replacingOccurrences(
        of:
          #"(?i)\b(?:[a-z][a-z0-9+.\-]*://|www\.|bok-(?:item|upload):)\S+|\[\d+(?:[,\s–-]+\d+)*\]|【[^】]*】"#,
        with: "", options: .regularExpression
      )
      .split(whereSeparator: \.isNewline)
      .compactMap { line -> String? in
        let words = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard words.contains(where: { $0.isLetter || $0.isNumber }),
          words.range(
            of: #"(?i)^(?:sources?|references?|photo credits?)\s*:?$"#,
            options: .regularExpression) == nil
        else { return nil }
        return
          words
          .replacingOccurrences(of: #"([.?!]) +\."#, with: "$1", options: .regularExpression)
          .replacingOccurrences(of: #" +([.,?!])"#, with: "$1", options: .regularExpression)
      }.joined(separator: "\n")
  }
}
