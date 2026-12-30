import ParallaxLogic
import QuickLook
import SwiftUI

struct Conversation: View {
  @Environment(Session.self) private var m
  @Environment(\.reducedMotion) private var reduce
  @State private var position: ScrollPosition

  @State private var firstUpdate: UUID?
  @State private var anchoredQuestion: UUID?
  @State private var hasDrawings: Bool

  init(target: UUID?, turns: [Exchange]) {
    // Earlier rich answers finish layout asynchronously. Start the update at a stable
    // leading edge so growing content above it cannot push it off screen.
    let focus = turns.first { $0.id == target && $0.isUpdate }?.id
    let rich = turns.contains { $0.canvas != nil }
    _hasDrawings = State(initialValue: rich)
    // Bound cold opening cost in long visual histories. Use the existing
    // earlier-messages affordance for the rest, keeping search targets intact.
    let page = target == nil ? Self.drawingPage(turns[...]) : nil
    _firstUpdate = State(initialValue: focus ?? page)
    _position = State(initialValue: target.flatMap { id in
      focus == nil ? ScrollPosition(id: id, anchor: .top) : nil
    } ?? ScrollPosition(idType: UUID.self, edge: .top))
  }
  private static func drawingPage(_ turns: ArraySlice<Exchange>) -> UUID? {
    var seen = Set<UUID>()
    for index in turns.indices.reversed() {
      if let id = turns[index].canvas?.id, seen.insert(id).inserted, seen.count > 8 {
        return turns[index + 1].id
      }
    }
    return nil
  }

  @State private var moreBelow = false
  @State private var viewport: CGFloat = 0
  @State private var copied: UUID?
  @State private var readingManually = false
  @State private var questionHeight: CGFloat = 0
  private var answerStarted: Bool {
    guard let last = m.turns.last else { return false }
    return !last.answer.isEmpty || last.surface != nil || last.canvas != nil
  }

  private func isStreaming(_ turn: Exchange) -> Bool {
    if m.busy { return true }
    guard let call = m.liveVoice, call.turn == turn.id else { return false }
    return call.speaking || turn.tools.contains { $0.state == "started" }
  }

  // Lazy stacks estimate offscreen heights. A drawing can be several screens
  // taller than its loading label, so keep one measured layout for these chats.
  @ViewBuilder private func messages<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    if hasDrawings {
      VStack(alignment: .leading, spacing: 25, content: content)
    } else {
      LazyVStack(alignment: .leading, spacing: 25, content: content)
    }
  }

  var body: some View {
    let start = firstUpdate.flatMap { id in m.turns.firstIndex { $0.id == id } } ?? 0
    let turns = m.turns.dropFirst(start)
    let latest = turns.last?.id
    let thread = m.thread
    let edge = m.composerBoundary
    let anchor = hasDrawings ? anchoredQuestion : nil
    ScrollView {
      messages {
        if start > 0 {
          Button {
            // Reveal the preceding update together with the follow-ups it prompted.
            anchoredQuestion = nil
            let previous = m.turns.prefix(start)
            firstUpdate = Self.drawingPage(previous) ?? previous.last(where: { $0.isUpdate })?.id
            position.scrollTo(edge: .top)
          } label: {
            Label("Earlier messages", systemImage: "chevron.up")
              .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
              .frame(maxWidth: .infinity, minHeight: Measure.hit)
          }
        }
        ForEach(turns) { turn in
          ExchangeView(
            turn: turn, streaming: turn.id == latest && isStreaming(turn), copied: $copied
          )
            .frame(
              maxWidth: .infinity,
              minHeight: turn.id == latest && turns.count > 1 ? viewport : nil,
              alignment: .topLeading
            )
            .padding(.horizontal, 20)
            .id(turn.id)
            .onGeometryChange(for: CGRect?.self) { proxy in
              guard turn.id == anchor else { return nil }
              return proxy.frame(in: .named("messages"))
            } action: { _, frame in
              // A revision may shrink the previous answer before the new one
              // is tall enough to scroll to. Recheck as it grows, until touch.
              guard let frame, anchoredQuestion == turn.id else { return }
              position.scrollTo(y: max(0, frame.minY))
            }
        }
      }.coordinateSpace(name: "messages").scrollTargetLayout()
        .onGeometryChange(for: Bool.self) { proxy in
          edge > 0 && proxy.frame(in: .global).maxY > edge + 35
        } action: {
          moreBelow = $0
        }
        .padding(.bottom, 10)
    }
    .scrollPosition($position, anchor: .top)
    .onChange(of: m.turns.last?.canvas != nil) { _, present in
      if present { hasDrawings = true }
    }
    .scrollDismissesKeyboard(.interactively)
    .onScrollGeometryChange(for: CGFloat.self) { g in
      max(0, g.containerSize.height - g.contentInsets.top - g.contentInsets.bottom - 10)
    } action: { _, height in
      viewport = height
    }
    .onPreferenceChange(QuestionHeight.self) { height in
      questionHeight = height
    }
    .onChange(of: answerStarted) { _, started in
      guard started, !readingManually, turns.count == 1, viewport > 80,
        questionHeight > viewport * 0.42
      else { return }
      withAnimation(reduce ? nil : Rhythm.change(false)) {
        position.scrollTo(y: max(0, questionHeight - viewport * 0.35))
      }
    }
    .onScrollPhaseChange { _, phase, context in
      if phase == .tracking || phase == .interacting { anchoredQuestion = nil }
      if phase == .interacting { readingManually = true }
      if phase == .idle, let thread, m.thread == thread, !m.temporary {
        let g = context.geometry
        if g.contentOffset.y + g.containerSize.height >= g.contentSize.height + g.contentInsets.bottom - 4 {
          readingManually = false
        }
        m.reading[thread] = max(0, g.contentOffset.y + g.contentInsets.top)
      }
    }
    // Anchor the question once. An answer growing below the fold never pulls the reader down.
    .onChange(of: latest, initial: true) { old, id in
      guard let id, m.searchTurn == nil else { return }
      // A spoken turn can arrive while the user is reading an earlier answer.
      // Only an explicit jump or a scroll back to the bottom should resume following.
      if old != id, readingManually, m.liveVoice?.isCurrent(in: m) == true { return }
      readingManually = false
      if let thread, !m.temporary, let y = m.reading[thread], old == id, y > 1 {
        anchoredQuestion = nil
        readingManually = m.liveVoice?.isCurrent(in: m) == true
        position.scrollTo(y: y)
      } else if turns.count == 1 {
        position.scrollTo(edge: .top)
      } else {
        anchoredQuestion = id
        if let thread { m.reading[thread] = nil }
        withAnimation(old == id || reduce ? nil : Rhythm.change(false)) {
          position.scrollTo(id: id, anchor: .top)
        }
      }
    }
    .task(id: viewport > 0 ? m.searchTurn : nil) {
      // Wait for the final minimum height of the last exchange before jumping to a match.
      guard viewport > 0, let target = m.searchTurn else { return }
      await Task.yield()
      guard !Task.isCancelled, m.searchTurn == target, m.thread == thread else { return }
      m.searchTurn = nil
      if m.turns.contains(where: { $0.id == target }) {
        anchoredQuestion = target
        readingManually = true
        if target == firstUpdate {
          position.scrollTo(edge: .top)
        } else {
          firstUpdate = nil
          position.scrollTo(id: target, anchor: .top)
        }
      } else {
        m.warning = "The match is outside the latest 100 messages."
      }
    }
    .safeAreaInset(edge: .bottom, spacing: -44) {
      Color.clear.frame(height: 44).allowsHitTesting(false).overlay(alignment: .bottom) {
        if moreBelow {
          Button {
            anchoredQuestion = nil
            readingManually = false
            withAnimation(reduce ? nil : Rhythm.change(false)) { position.scrollTo(edge: .bottom) }
          } label: {
            Image(systemName: "arrow.down").glyph(15, weight: .semibold)
              .frame(width: 33, height: 33).glass(17).frame(width: Measure.hit, height: Measure.hit)
          }.accessibilityLabel("Jump to latest").transition(.opacity)
        }
      }.animation(Rhythm.change(reduce), value: moreBelow)
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      Color.clear.frame(height: 60).allowsHitTesting(false).overlay(alignment: .bottom) {
        if copied != nil {
          Label("Copied", systemImage: "checkmark.circle.fill")
            .font(.subheadline.weight(.medium)).padding(.horizontal, 18)
            .frame(minHeight: 42).glass(22).allowsHitTesting(false)
            .offset(y: 42).transition(.opacity)
        }
      }
    }
    .task(id: copied) {
      guard copied != nil else { return }
      UIAccessibility.post(notification: .announcement, argument: "Copied")
      try? await Task.sleep(for: .milliseconds(1450))
      if !Task.isCancelled { copied = nil }
    }
    .sensoryFeedback(Feedback.confirm, trigger: copied) { _, new in new != nil }
    .animation(Rhythm.change(reduce), value: copied)
  }
}

private struct QuestionHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct ExchangeView: View {
  let turn: Exchange
  let streaming: Bool
  @Binding var copied: UUID?
  @Environment(Session.self) private var m
  @Environment(\.reducedMotion) private var reduce
  @State private var replace = false
  @State private var quietWait = false
  private var progress: Int { streaming && turn.surface == nil && turn.canvas == nil ? turn.answer.utf8.count : 0 }
  private var uploaded: [InputDocument.Source] {
    turn.localFiles.map(InputDocument.Source.local) + turn.uploads.map(InputDocument.Source.remote)
  }

  // Only resolve references against user uploads already present in this conversation.
  // A numeric reference is local to one question, including documents in its numbering.
  private var uploadPhotos: [String: InputDocument.Selection] {
    guard turn.answer.contains("bok-upload:") else { return [:] }
    var result = [String: InputDocument.Selection]()
    let files = uploaded
    let photos = files.filter(\.photo)
    for (offset, file) in files.enumerated() where file.photo {
      result["bok-upload:\(offset + 1)"] = .init(file: file, group: photos)
    }
    for previous in m.turns.prefix(while: { $0.id != turn.id }).suffix(6) {
      let prior = previous.uploads.map(InputDocument.Source.remote).filter(\.photo)
      for file in prior {
        result["bok-upload:" + file.id] = .init(file: file, group: prior)
      }
    }
    return result
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if turn.isUpdate {
        HStack {
          Label("Assistant update", systemImage: "sparkles")
            .accessibilityIdentifier("Assistant update")
          if let stamp = turn.updateDate, let date = LibraryGroup.date(stamp) {
            Text(date, format: .dateTime.day().month(.abbreviated).hour().minute())
              .onScrollVisibilityChange { visible in
                if visible, stamp > m.lastSeenUpdate { m.lastSeenUpdate = stamp }
              }
          }
        }.font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      } else {
      VStack(alignment: .trailing, spacing: 7) {
        SentDocuments(files: uploaded)
        if let title = turn.attachmentTitle {
          Label(title, systemImage: "paperclip").font(TypeStyle.caption).lineLimit(2)
            .foregroundStyle(Ink.secondary).padding(.horizontal, 6)
        }
        SelectablePassage(AttributedString(turn.question), color: Ink.primary)
          .accessibilityIdentifier("Sent question")
          .padding(.horizontal, 16).padding(.vertical, 11)
          .background(Ink.Data.water.opacity(0.23), in: .rect(cornerRadius: 22))
        ForEach(turn.steers) { message in
          SelectablePassage(AttributedString(message.text), color: Ink.primary, spacing: 3)
            .accessibilityIdentifier("Steering message")
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(Ink.Data.water.opacity(0.23), in: .rect(cornerRadius: 22))
        }
      }.padding(.leading, 35).frame(maxWidth: .infinity, alignment: .trailing)
        .background {
          if streaming {
            GeometryReader { p in
              Color.clear.preference(key: QuestionHeight.self, value: p.size.height)
            }
          }
        }
      }
      if streaming && turn.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && turn.surface == nil && turn.canvas == nil,
        let progress = turn.tools.last(where: { $0.label == "Progress" }),
        let note = progress.detail, !note.isEmpty
      {
        Text(LibraryMarkdown.inline(note)).font(TypeStyle.body).foregroundStyle(Ink.passage)
          .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityIdentifier("Live update")
          .id(progress.ref).transition(.opacity)
      }
      if !turn.tools.isEmpty || !turn.citations.isEmpty
        || (streaming && turn.answer.isEmpty && turn.surface == nil && turn.canvas == nil)
      {
        ToolProgress(
          events: turn.tools, waiting: streaming && turn.answer.isEmpty && turn.surface == nil && turn.canvas == nil,
          streaming: streaming, citations: turn.citations)
      }
      if !turn.answer.isEmpty {
        ReplyText(
          text: turn.answer, streaming: streaming, citations: turn.citations,
          loadPhotos: turn.attachmentTitle == nil
            && turn.tools.contains { $0.label == "Web search" },
          originals: turn.tools.flatMap { $0.matches ?? [] }, uploadPhotos: uploadPhotos, copy: copy
        )
        .id(turn.replay)
        .accessibilityElement(children: .contain).accessibilityIdentifier("Answer prose")
      }
      if quietWait && progress > 0 && turn.tools.isEmpty {
        WorkingLabel().transition(.opacity)
      }
      if let view = turn.canvas {
        if m.turns.last(where: { $0.canvas?.id == view.id })?.id == turn.id {
          let owner = m.temporary ? nil : m.thread
          LiveAnswerView(answer: view, thread: owner, program: m.edits.drawing(turn.id, thread: owner))
            .id(view.id)
        } else {
          Label("Updated below", systemImage: "arrow.down")
            .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
        }
      }
      if let surface = turn.surface {
        NativeAnswer(message: surface, turnID: turn.id, streaming: streaming)
      }
      ForEach(turn.files) { file in ReplyDocument(file: file) }
      if let notice = turn.notice {
        Text(notice).font(TypeStyle.detail).foregroundStyle(
          turn.interrupted ? Ink.warning : Ink.secondary
        )
        .textSelection(.enabled)
      }
      if turn.disconnected && !streaming {
        Button("Reconnect to answer", systemImage: "arrow.clockwise") { m.resume(turn.id) }
          .buttonStyle(.glass).disabled(m.busy)
      }
      if turn.interrupted && turn.notice != nil && !m.busy && m.turns.last?.id == turn.id && m.input != turn.fullQuestion {
        Button("Edit question", systemImage: "pencil") {
          if (!m.input.isEmpty && m.input != turn.fullQuestion)
            || (m.attachment != nil && m.attachment?.title != turn.attachmentTitle)
            || !m.localFiles.isEmpty
          {
            replace = true
          } else {
            edit()
          }
        }.buttonStyle(.glass).disabled(m.busy)
          .confirmationDialog(
            "Replace the unsent question?", isPresented: $replace, titleVisibility: .visible
          ) {
            Button("Replace", role: .destructive) {
              m.attach(nil)
              edit()
            }
          }
      }
      if let id = turn.draft {
        Button("Review draft") { Task { await m.review(id) } }.buttonStyle(.glass)
      }
      if !streaming && (!turn.answer.isEmpty || turn.surface != nil || turn.canvas != nil) {
        ReplyActions(turn: turn, copy: copy).padding(.top, -9)
          .transition(.opacity)
      }
    }.animation(Rhythm.tap(reduce), value: streaming)
      .task(id: progress) {
        if quietWait { quietWait = false }
        guard progress > 0 else { return }
        try? await Task.sleep(for: .milliseconds(700))
        if !Task.isCancelled { quietWait = true }
      }
  }

  private func edit() {
    m.input = turn.fullQuestion
    if m.localFiles.isEmpty && !turn.localFiles.isEmpty { m.addFiles(turn.localFiles) }
    if !turn.uploads.isEmpty || (turn.attachmentTitle != nil && m.attachment == nil) {
      m.warning = "Attach the original source again before sending."
    }
    m.composerFocused = true
  }

  private func copy(_ text: String) {
    UIPasteboard.general.string = text
    copied = UUID()
  }
}

private struct ReplyActions: View {
  let turn: Exchange
  let copy: (String) -> Void
  @Environment(Session.self) private var m
  @State private var saving = false
  @State private var savedText: String?

  // Include interactive content even for panel-only replies.
  private var export: String { turn.readable(checks: m.checks) }

  var body: some View {
    let text = export
    let saved = savedText == text
    HStack(spacing: 2) {
      Button {
        copy(text)
      } label: {
        Image(systemName: "square.on.square").frame(width: Measure.hit, height: Measure.hit)
      }.accessibilityLabel("Copy")
      ShareLink(item: text) {
        Image(systemName: "square.and.arrow.up").frame(width: Measure.hit, height: Measure.hit)
      }.accessibilityLabel("Share")
      if m.liveVoice == nil && !turn.interrupted && !turn.disconnected && !turn.answer.isEmpty {
        ReadReply(turn: turn)
      }
      if !m.temporary {
        Button {
          if saved { m.sheet = .saved } else { Task { await save(text) } }
        } label: {
          Group {
            if saving {
              LoadingMark().controlSize(.small)
            } else {
              Image(systemName: saved ? "bookmark.fill" : "bookmark")
            }
          }.frame(width: Measure.hit, height: Measure.hit)
        }.accessibilityLabel(saved ? "View saved" : "Save").disabled(saving)
      }
      Spacer()
      Menu {
        if let model = turn.model { Text(model) }
        if let surface = turn.surface {
          Text("Shown · " + surface.items.map { $0.panel.kind.rawValue }.joined(separator: ", "))
        } else if turn.notice == nil {
          Text("Text only")
        }
        if let decision = turn.format {
          if !decision.components.isEmpty {
            Text("Suggested · " + decision.components.joined(separator: ", "))
          }
          Text("Format decision · \(decision.seconds, specifier:"%.2f") s")
        }
        if let usage = turn.usage {
          Text("\(usage.input ?? 0) in · \(usage.output ?? 0) out")
        }
        if let elapsed = turn.elapsed { Text("\(elapsed, specifier: "%.1f") seconds") }
        Button("Copy question", systemImage: "doc.on.doc") { copy(turn.fullQuestion) }
      } label: {
        Image(systemName: "ellipsis").frame(width: Measure.hit, height: Measure.hit)
      }.accessibilityLabel("Reply details")
    }.font(.system(size: 15, weight: .medium)).foregroundStyle(Ink.secondary)
      .padding(.horizontal, -9).sensoryFeedback(Feedback.confirm, trigger: savedText)
  }

  private func save(_ text: String) async {
    guard !saving, savedText != text, let c = m.connection else { return }
    saving = true
    defer { saving = false }
    do {
      let data = try JSONEncoder().encode([
        "title": String(turn.question.prefix(150)), "body": text, "source": "Conversation",
      ])
      let _: Item = try await c.fetch("notes/saved", method: "POST", json: data)
      guard m.connection?.token == c.token else { return }
      savedText = text
      UIAccessibility.post(notification: .announcement, argument: "Saved")
    } catch {
      if m.connection?.token == c.token { m.warning = error.localizedDescription }
    }
  }
}

private struct ReplyDocument: View {
  let file: ReplyFile
  @Environment(Session.self) private var model
  @State private var saved: URL?
  @State private var preview: URL?
  @State private var error: String?
  @State private var loading = false

  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Button {
          if let saved { preview = saved } else { Task { await open() } }
        } label: {
          HStack {
            if loading { LoadingMark() } else { Image(systemName: "doc") }
            VStack(alignment: .leading) {
              Text(verbatim: file.name).font(TypeStyle.detail).lineLimit(2)
              Text(ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file))
                .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.disabled(loading)
        if let saved {
          ShareLink(item: saved) { Image(systemName: "square.and.arrow.up") }
            .accessibilityLabel("Share file")
        }
      }.padding().background(Ink.message, in: .rect(cornerRadius: 18))
      if let error { Text(error).font(TypeStyle.caption).foregroundStyle(Ink.warning) }
    }.quickLookPreview($preview)
  }

  private func open() async {
    guard let connection = model.connection, let id = UUID(uuidString: file.id),
      URL(fileURLWithPath: file.name).lastPathComponent == file.name,
      ![".", "..", ""].contains(file.name) else { error = "Check your connection."; return }
    loading = true
    defer { loading = false }
    do {
      let (data, response) = try await Connection.session.data(
        for: connection.request("files/" + file.id))
      try connection.check(response)
      guard model.connection == connection, data.count == file.bytes else {
        throw Failure("The file didn’t download completely.")
      }
      let folder = FileManager.default.temporaryDirectory.appending(path: id.uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let url = folder.appendingPathComponent(file.name)
      try data.write(to: url, options: [.atomic, .completeFileProtection])
      saved = url
      preview = url
      error = nil
    } catch { self.error = error.localizedDescription }
  }
}
