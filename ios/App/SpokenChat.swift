import SwiftUI

/// A voice session belongs to one visible conversation. Never infer its answer from
/// the newest message after navigating away, reopening a thread or retrying a turn.
@MainActor @Observable final class SpokenChat {
  struct Panel: Identifiable {
    enum Step {
      case recording
      case submitting(String)
      case waiting
      case speaking(String)
    }
    let id = UUID()
    let step: Step
    let account: UUID
    let thread: String?
    let temporary: Bool
    let turn: UUID?
    let sent: Int

    @MainActor init(_ step: Step, in m: Session) {
      self.step = step
      account = m.account
      thread = m.thread
      temporary = m.temporary
      turn = m.turns.last?.id
      sent = m.sentCount
    }

    @MainActor func matches(_ m: Session) -> Bool {
      guard account == m.account, thread == m.thread, temporary == m.temporary,
        turn == m.turns.last?.id, sent == m.sentCount,
        m.area == .home, !m.menu, m.sheet == nil, !m.opening, m.openFailure == nil,
        m.connection != nil, m.attachment == nil, m.localFiles.isEmpty, m.staged == nil
      else { return false }
      if case .submitting(let text) = step { return m.input == text && !m.busy }
      return m.input.isEmpty
    }
  }

  private(set) var panel: Panel?

  func canStart(in m: Session) -> Bool {
    panel == nil && m.connection != nil && !m.busy && m.input.isEmpty && m.attachment == nil
      && m.localFiles.isEmpty && m.staged == nil
      && !m.opening && m.openFailure == nil && m.turns.last?.disconnected != true
  }

  func begin(in m: Session) {
    guard canStart(in: m), m.area == .home, !m.menu, m.sheet == nil,
      UIApplication.shared.applicationState == .active
    else { return }
    m.composerFocused = false
    panel = Panel(.recording, in: m)
  }

  fileprivate func close(_ origin: Panel) {
    if origin.id == panel?.id { panel = nil }
  }

  fileprivate func transcript(_ text: String, send: Bool, from origin: Panel, in m: Session) {
    guard origin.id == panel?.id, origin.matches(m), !m.busy else {
      close(origin)
      return
    }
    let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !question.isEmpty else {
      close(origin)
      return
    }
    m.acceptDictation(question)
    let active = UIApplication.shared.applicationState == .active
    if send && active {
      panel = Panel(.submitting(question), in: m)
    } else {
      close(origin)
      m.composerFocused = active
    }
  }

  fileprivate func submit(_ origin: Panel, in m: Session) async {
    guard case .submitting(let text) = origin.step, origin.id == panel?.id, origin.matches(m),
      !Task.isCancelled, UIApplication.shared.applicationState == .active
    else {
      close(origin)
      return
    }
    // Session.send appends the turn before returning. A new chat receives its thread here.
    await m.send()
    guard origin.id == panel?.id, m.account == origin.account,
      m.temporary == origin.temporary, origin.thread == nil || origin.thread == m.thread,
      m.sentCount == origin.sent + 1, let turn = m.turns.last, turn.id != origin.turn,
      turn.question == text, !Task.isCancelled, UIApplication.shared.applicationState == .active
    else {
      close(origin)
      return
    }
    panel = Panel(.waiting, in: m)
  }

  fileprivate func completed(_ origin: Panel, in m: Session) {
    guard case .waiting = origin.step, origin.id == panel?.id, !m.busy else { return }
    guard origin.matches(m), let turn = m.turns.last, !turn.interrupted, !turn.disconnected,
      UIApplication.shared.applicationState == .active
    else {
      close(origin)
      return
    }
    let speech = SpokenAnswer.prose(turn.answer)
    guard !speech.isEmpty else {
      close(origin)
      return
    }
    panel = Panel(.speaking(speech), in: m)
  }
}

struct SpokenChatPanel: View {
  let panel: SpokenChat.Panel
  @Environment(Session.self) private var m
  @Environment(\.scenePhase) private var phase

  @AppStorage("refineDictation") private var review = false
  @State private var reviewing: Transcript?
  private struct Transcript: Identifiable {
    let id = UUID()
    let text: String
    let refine: Bool
  }

  private func close() { m.spokenChat.close(panel) }

  var body: some View {
    Group {
      if panel.matches(m) {
        controls
      } else {
        Color.clear.frame(height: 0)
      }
    }
    .onChange(of: panel.matches(m), initial: true) { _, valid in if !valid { close() } }
    .onChange(of: m.connection) { close() }
    .onChange(of: phase) {
      // Capture owns permission prompts and interrupted drafts. A pending answer
      // must never begin speaking when the app comes back into the foreground.
      if case .recording = panel.step { return }
      if phase != .active { close() }
    }
    .onDisappear { close() }
  }

  @ViewBuilder private var controls: some View {
    switch panel.step {
    case .recording:
      StudioCapture(
        onFinish: { text in
          if review {
            reviewing = Transcript(text: text, refine: true)
          } else {
            m.spokenChat.transcript(text, send: true, from: panel, in: m)
          }
        },
        onEdit: { reviewing = Transcript(text: $0, refine: false) },
        onCancel: close, chat: true, review: review
      )
      .sheet(item: $reviewing) { value in
        PromptReview(original: value.text, autoReview: value.refine) { text, send in
          reviewing = nil
          m.spokenChat.transcript(text, send: send, from: panel, in: m)
        }
      }
    case .submitting:
      WorkingLabel(title: "Sending your question")
        .task { await m.spokenChat.submit(panel, in: m) }
    case .waiting:
      VStack(alignment: .leading, spacing: Measure.gap) {
        WorkingLabel(title: "Bok will read the reply aloud")
        HStack {
          Button("Text only") { close() }
          Spacer()
          Button("Stop answer") {
            guard m.spokenChat.panel?.id == panel.id, panel.matches(m) else { return }
            close()
            m.stop()
          }
        }.font(TypeStyle.filter).frame(minHeight: Measure.hit)
      }
      .padding(Measure.content).tile()
      .onChange(of: m.busy, initial: true) {
        guard phase == .active else {
          close()
          return
        }
        m.spokenChat.completed(panel, in: m)
      }
    case .speaking(let text):
      StudioReader(
        text: text, onClose: close,
        onTurn: {
          guard m.spokenChat.panel?.id == panel.id, panel.matches(m), phase == .active else {
            return
          }
          close()
          m.spokenChat.begin(in: m)
        })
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
      guard phase == .active, m.spokenChat.panel == nil else { return }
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
    .disabled(m.spokenChat.panel != nil)
    .sheet(item: $reading) { item in
      StudioReader(text: item.text, onClose: { reading = nil }, onTurn: nil)
        .padding(Measure.gutter)
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
    .onChange(
      of: reading != nil && (phase != .active || m.area != .home || m.sheet != nil || m.menu)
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
