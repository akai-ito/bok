import Charts
import ParallaxLogic
import QuickLook
import SwiftUI

struct Conversation: View {
  @Environment(Session.self) private var m
  @Environment(\.reducedMotion) private var reduce
  @State private var position = ScrollPosition(edge: .top)
  @State private var moreBelow = false
  @State private var viewport: CGFloat = 0
  @State private var copied: UUID?
  @State private var readingManually = false
  @State private var questionHeight: CGFloat = 0
  private var answerStarted: Bool {
    guard let last = m.turns.last else { return false }
    return !last.answer.isEmpty || last.panel != nil
  }

  var body: some View {
    let turns = m.turns
    let latest = turns.last?.id
    let thread = m.thread
    let edge = m.composerBoundary
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 25) {
        ForEach(turns) { turn in
          ExchangeView(turn: turn, streaming: turn.id == latest && m.busy, copied: $copied)
            .frame(
              maxWidth: .infinity,
              minHeight: turn.id == latest && turns.count > 1 ? viewport : nil,
              alignment: .topLeading
            )
            .padding(.horizontal, 20)
        }
      }.scrollTargetLayout()
        .onGeometryChange(for: Bool.self) { proxy in
          edge > 0 && proxy.frame(in: .global).maxY > edge + 35
        } action: {
          moreBelow = $0
        }
        .padding(.bottom, 10)
    }
    .scrollPosition($position)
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
      if phase == .interacting { readingManually = true }
      if phase == .idle, let thread, m.thread == thread, !m.temporary {
        let g = context.geometry
        m.reading[thread] = max(0, g.contentOffset.y + g.contentInsets.top)
      }
    }
    // Anchor the question once. An answer growing below the fold never pulls the reader down.
    .onChange(of: latest, initial: true) { old, id in
      guard let id, m.searchTurn == nil else { return }
      readingManually = false
      if let thread, !m.temporary, let y = m.reading[thread], old == id, y > 1 {
        position.scrollTo(y: y)
      } else if turns.count == 1 {
        position.scrollTo(edge: .top)
      } else {
        if let thread { m.reading[thread] = nil }
        withAnimation(old == id || reduce ? nil : Rhythm.change(false)) {
          position.scrollTo(id: id, anchor: .top)
        }
      }
    }
    .task(id: m.searchTurn) {
      guard let target = m.searchTurn else { return }
      await Task.yield()
      guard !Task.isCancelled, m.searchTurn == target, m.thread == thread else { return }
      m.searchTurn = nil
      if turns.contains(where: { $0.id == target }) {
        readingManually = true
        position.scrollTo(id: target, anchor: .top)
      } else {
        m.warning = "The match is outside the latest 100 messages."
      }
    }
    .safeAreaInset(edge: .bottom, spacing: -44) {
      Color.clear.frame(height: 44).allowsHitTesting(false).overlay(alignment: .bottom) {
        if moreBelow {
          Button {
            withAnimation(reduce ? nil : Rhythm.change(false)) { position.scrollTo(edge: .bottom) }
          } label: {
            Image(systemName: "arrow.down").glyph(15, weight: .semibold)
              .frame(width: 33, height: 33).glass(17).frame(width: Measure.hit, height: Measure.hit)
          }.accessibilityLabel("Jump to latest").transition(.opacity)
        }
      }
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
    .animation(Rhythm.change(reduce), value: moreBelow)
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
  private var progress: Int { streaming && turn.panel == nil ? turn.answer.utf8.count : 0 }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .trailing, spacing: 7) {
        if let title = turn.attachmentTitle {
          Label(title, systemImage: "paperclip").font(TypeStyle.caption).lineLimit(2)
            .foregroundStyle(Ink.secondary).padding(.horizontal, 6)
        }
        Text(verbatim: turn.question).lineSpacing(4).textSelection(.enabled)
          .accessibilityIdentifier("Sent question")
          .padding(.horizontal, 16).padding(.vertical, 11)
          .background(Ink.message, in: .rect(cornerRadius: 22))
      }.padding(.leading, 35).frame(maxWidth: .infinity, alignment: .trailing)
        .background {
          if streaming {
            GeometryReader { p in
              Color.clear.preference(key: QuestionHeight.self, value: p.size.height)
            }
          }
        }
      if !turn.tools.isEmpty || (streaming && turn.answer.isEmpty && turn.panel == nil) {
        ToolProgress(
          events: turn.tools, waiting: streaming && turn.answer.isEmpty && turn.panel == nil,
          streaming: streaming, model: turn.model)
      }
      if !turn.answer.isEmpty {
        ReplyText(text: turn.answer, streaming: streaming, copy: copy)
          .accessibilityElement(children: .contain).accessibilityIdentifier("Answer prose")
      }
      if quietWait && progress > 0 && turn.tools.isEmpty {
        WorkingLabel().transition(.opacity)
      }
      if let panel = turn.panel {
        if panel.kind == .list {
          CheckableAnswer(
            panel: panel, streaming: streaming,
            checked: Binding(get: { m.checks[turn.id] ?? [] }, set: { m.checks[turn.id] = $0 }))
        } else {
          ChartAnswer(panel: panel, turnID: turn.id)
        }
      }
      ForEach(turn.files) { file in ReplyDocument(file: file) }
      if let notice = turn.notice {
        Text(notice).font(TypeStyle.detail).foregroundStyle(
          turn.interrupted ? Ink.warning : Ink.secondary
        )
        .textSelection(.enabled)
      }
      if turn.interrupted && !streaming && m.input != turn.question {
        Button("Edit question", systemImage: "pencil") {
          if (!m.input.isEmpty && m.input != turn.question)
            || (m.attachment != nil && m.attachment?.title != turn.attachmentTitle)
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
      if !streaming && (!turn.answer.isEmpty || turn.panel != nil) {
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
    m.input = turn.question
    if turn.attachmentTitle != nil && m.attachment == nil {
      m.warning = "Attach the original source again before sending."
    }
    m.composerFocused = true
  }

  private func copy(_ text: String) {
    UIPasteboard.general.string = text
    copied = UUID()
  }
}

private struct ToolProgress: View {
  let events: [Event]
  let waiting: Bool
  let streaming: Bool
  let model: String?

  var body: some View {
    let active = events.last { $0.state == "started" }
    let working = streaming && (waiting || active != nil)
    HStack(spacing: 8) {
      if working {
        WorkingLabel(title: active?.label ?? "Working")
      } else if !events.isEmpty {
        Menu {
          ForEach(events.indices, id: \.self) { i in
            let event = events[i]
            Label(
              event.label ?? "Tool",
              systemImage: event.state == "finished"
                ? "checkmark.circle" : streaming ? "circle.dotted" : "pause.circle")
          }
        } label: {
          HStack(spacing: 6) {
            Text(active?.label ?? events.last?.label ?? "Tools")
            if events.count > 1 { Text("· \(events.count) steps") }
            Image(systemName: "chevron.down").glyph(10)
          }.frame(minHeight: 38)
        }.accessibilityHint("Show tool activity")
      }
    }.font(TypeStyle.caption).foregroundStyle(Ink.secondary)
  }
}

private struct ReplyActions: View {
  let turn: Exchange
  let copy: (String) -> Void
  @Environment(Session.self) private var m
  @State private var saving = false
  @State private var saved = false

  // Include interactive content even for panel-only replies.
  private var export: String {
    guard let panel = turn.panel else { return turn.answer }
    let checks = m.checks[turn.id] ?? []
    let rows = panel.items.enumerated().map { index, point in
      if let value = point.value, panel.kind == .chart {
        return point.label + "  " + value.formatted() + (panel.unit.isEmpty ? "" : " " + panel.unit)
      }
      return (checks.contains(index) ? "☑ " : "☐ ") + point.label
        + (point.quantity.map { " · " + $0 } ?? "")
    }
    return ([turn.answer, panel.title] + rows).filter { !$0.isEmpty }.joined(separator: "\n")
  }

  var body: some View {
    let text = export
    HStack(spacing: 2) {
      Button {
        copy(text)
      } label: {
        Image(systemName: "square.on.square").frame(width: Measure.hit, height: Measure.hit)
      }.accessibilityLabel("Copy")
      ShareLink(item: text) {
        Image(systemName: "square.and.arrow.up").frame(width: Measure.hit, height: Measure.hit)
      }.accessibilityLabel("Share")
      if !m.temporary {
        Button {
          if saved { m.sheet = .saved } else { Task { await save(text) } }
        } label: {
          Group {
            if saving {
              ProgressView().controlSize(.small)
            } else {
              Image(systemName: saved ? "bookmark.fill" : "bookmark")
            }
          }.frame(width: Measure.hit, height: Measure.hit)
        }.accessibilityLabel(saved ? "View saved" : "Save").disabled(saving)
      }
      Spacer()
      Menu {
        if let model = turn.model { Text(model) }
        if let usage = turn.usage {
          Text("\(usage.input ?? 0) in · \(usage.output ?? 0) out")
        }
        if let elapsed = turn.elapsed { Text("\(elapsed, specifier: "%.1f") seconds") }
        Button("Copy question", systemImage: "doc.on.doc") { copy(turn.question) }
      } label: {
        Image(systemName: "ellipsis").frame(width: Measure.hit, height: Measure.hit)
      }.accessibilityLabel("Reply details")
    }.font(.system(size: 15, weight: .medium)).foregroundStyle(Ink.secondary)
      .padding(.horizontal, -9).sensoryFeedback(Feedback.confirm, trigger: saved)
  }

  private func save(_ text: String) async {
    guard !saving, !saved, let c = m.connection else { return }
    saving = true
    defer { saving = false }
    do {
      let data = try JSONEncoder().encode([
        "title": String(turn.question.prefix(150)), "body": text, "source": "Conversation",
      ])
      let _: Item = try await c.fetch("notes/saved", method: "POST", json: data)
      guard m.connection?.token == c.token else { return }
      saved = true
      UIAccessibility.post(notification: .announcement, argument: "Saved")
    } catch {
      if m.connection?.token == c.token { m.warning = error.localizedDescription }
    }
  }
}

private struct ChartAnswer: View {
  let panel: Panel
  let turnID: UUID
  @Environment(Session.self) private var model
  @Environment(\.reducedMotion) private var reduce
  private var table: Bool { model.chartTables.contains(turnID) }
  private var selected: Int { panel.selectedIndex(model.chartSelections[turnID]) }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Text(panel.title).font(TypeStyle.headline).accessibilityAddTraits(.isHeader)
        Spacer(minLength: 0)
        Button {
          if table { model.chartTables.remove(turnID) } else { model.chartTables.insert(turnID) }
        } label: {
          Image(systemName: table ? "chart.xyaxis.line" : "tablecells")
            .glyph(17).frame(width: Measure.hit, height: Measure.hit)
        }.accessibilityLabel("Toggle table").accessibilityValue(table ? "Table" : "Chart")
      }.frame(minHeight: 38)
      if !table {
        graph
      } else {
        ForEach(panel.items.indices, id: \.self) { i in
          row(i)
          if i < panel.items.count - 1 { Divider() }
        }
      }
    }.padding(.horizontal, 16).padding(.vertical, 12).tile()
      .animation(Rhythm.tap(reduce), value: table)
      .sensoryFeedback(Feedback.selection, trigger: selected)
  }

  private func amount(_ i: Int) -> String {
    guard let value = panel.items[i].value else { return "—" }
    return value.formatted() + (panel.unit.isEmpty ? "" : " " + panel.unit)
  }

  private func row(_ i: Int) -> some View {
    let marked = i == selected
    return Button {
      model.chartSelections[turnID] = i
    } label: {
      HStack(spacing: 11) {
        Text(panel.items[i].label).multilineTextAlignment(.leading)
        Spacer(minLength: 0)
        Text(amount(i)).monospacedDigit().fontWeight(marked ? .semibold : .regular)
        Image(systemName: "checkmark").glyph(14).foregroundStyle(Ink.accent).opacity(marked ? 1 : 0)
      }.frame(minHeight: Measure.hit).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(marked ? .isSelected : [])
  }

  private var graph: some View {
    let i = selected
    return VStack(alignment: .leading, spacing: 13) {
      HStack(alignment: .firstTextBaseline) {
        Text(amount(i)).font(.title).monospacedDigit().minimumScaleFactor(0.65)
        Spacer()
        Text(panel.items[i].label).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
      Chart {
        ForEach(panel.items.indices, id: \.self) { n in
          if let y = panel.items[n].value {
            LineMark(x: .value("Position", n), y: .value(panel.unit, y)).foregroundStyle(Ink.accent)
            PointMark(x: .value("Position", n), y: .value(panel.unit, y))
              .foregroundStyle(n == i ? Color.white : Ink.secondary).symbolSize(n == i ? 80 : 32)
              .accessibilityLabel(panel.items[n].label).accessibilityValue(amount(n))
          }
        }
      }.chartXAxis {
        AxisMarks(values: panel.axisLabels) { value in
          if let j = value.as(Int.self), panel.items.indices.contains(j) {
            AxisValueLabel(centered: false, anchor: .top, collisionResolution: .disabled) {
              Text(panel.items[j].label).lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: 56)
            }
          }
        }
      }.chartXScale(range: .plotDimension(startPadding: 30, endPadding: 32))
        .chartYAxis { AxisMarks(position: .leading) }
        .chartXSelection(
          value: Binding<Int?>(
            get: { selected },
            set: { number in
              if let number, panel.items.indices.contains(number), number != selected {
                model.chartSelections[turnID] = number
              }
            })
        )
        .frame(height: 164)
    }.padding(.bottom, 6)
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
            if loading { ProgressView() } else { Image(systemName: "doc") }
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
