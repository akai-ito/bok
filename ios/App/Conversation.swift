import Charts
import SwiftUI

struct Conversation: View {
  @Environment(Session.self) private var m
  @Environment(\.accessibilityReduceMotion) private var reduce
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
              .frame(width: 33, height: 33).glass(17).frame(width: 44, height: 44)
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
    .sensoryFeedback(.success, trigger: copied) { _, new in new != nil }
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
  @State private var replace = false
  @State private var quietWait = false
  private var progress: Int { streaming && turn.panel == nil ? turn.answer.utf8.count : 0 }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .trailing, spacing: 7) {
        if let title = turn.attachmentTitle {
          Label(title, systemImage: "paperclip").font(.footnote).lineLimit(2)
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
        if panel.kind == "list" {
          CheckableAnswer(panel: panel, turnID: turn.id, streaming: streaming)
        } else {
          Interactive(panel: panel, turnID: turn.id)
        }
      }
      if let notice = turn.notice {
        Text(notice).font(.subheadline).foregroundStyle(
          turn.interrupted ? Color.orange : Ink.secondary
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
              m.attachment = nil
              m.draftFor = nil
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
    }.animation(.easeOut(duration: 0.18), value: streaming)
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
    }.font(.footnote).foregroundStyle(Ink.secondary)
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
      if let value = point.value, panel.kind == "chart" {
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
        Image(systemName: "square.on.square").frame(width: 44, height: 44)
      }.accessibilityLabel("Copy")
      ShareLink(item: text) {
        Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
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
          }.frame(width: 44, height: 44)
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
        Image(systemName: "ellipsis").frame(width: 44, height: 44)
      }.accessibilityLabel("Reply details")
    }.font(.system(size: 15, weight: .medium)).foregroundStyle(Ink.secondary)
      .padding(.horizontal, -9).sensoryFeedback(.success, trigger: saved)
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

private struct Interactive: View {
  let panel: Panel
  let turnID: UUID
  @Environment(Session.self) private var model
  @Environment(\.accessibilityReduceMotion) private var reduce
  private var checked: Set<Int> { model.checks[turnID] ?? [] }
  private var table: Bool { model.chartTables.contains(turnID) }
  private var selected: Int {
    min(
      max(model.chartSelections[turnID] ?? (panel.items.count - 1), 0),
      max(0, panel.items.count - 1))
  }
  private var axisLabels: [Int] {
    let last = panel.items.count - 1
    if last <= 3 { return Array(panel.items.indices) }
    return (0...3).map { Int((Double(last * $0) / 3).rounded()) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Text(panel.title).font(.headline).accessibilityAddTraits(.isHeader)
        Spacer(minLength: 0)
        if panel.kind == "chart" {
          Button {
            if table { model.chartTables.remove(turnID) } else { model.chartTables.insert(turnID) }
          } label: {
            Image(systemName: table ? "chart.xyaxis.line" : "tablecells")
              .glyph(17).frame(width: 44, height: 44)
          }.accessibilityLabel("Toggle table").accessibilityValue(table ? "Table" : "Chart")
        } else {
          Text("\(checked.count)/\(panel.items.count)").font(.footnote).monospacedDigit()
            .foregroundStyle(Ink.secondary)
        }
      }.frame(minHeight: 38)
      if panel.kind == "chart" && !table && !panel.items.isEmpty {
        graph
      } else {
        ForEach(panel.items.indices, id: \.self) { i in
          row(i)
          if i < panel.items.count - 1 { Divider() }
        }
      }
    }.padding(.horizontal, 16).padding(.vertical, 12).tile()
      .animation(reduce ? nil : .easeInOut(duration: 0.18), value: table)
      .sensoryFeedback(.selection, trigger: selected)
      .sensoryFeedback(.selection, trigger: checked)
  }

  private func amount(_ i: Int) -> String {
    guard let value = panel.items[i].value else { return "—" }
    return value.formatted() + (panel.unit.isEmpty ? "" : " " + panel.unit)
  }

  private func row(_ i: Int) -> some View {
    let list = panel.kind == "list"
    let marked = list ? checked.contains(i) : i == selected
    return Button {
      if list {
        var next = checked
        if !next.insert(i).inserted { next.remove(i) }
        model.checks[turnID] = next
      } else {
        model.chartSelections[turnID] = i
      }
    } label: {
      HStack(spacing: 11) {
        if list {
          Image(systemName: marked ? "checkmark.circle.fill" : "circle")
            .font(.title3).foregroundStyle(marked ? sea : Ink.secondary)
        }
        Text(panel.items[i].label).strikethrough(list && marked)
          .multilineTextAlignment(.leading)
        Spacer(minLength: 0)
        if !list {
          Text(amount(i)).monospacedDigit().fontWeight(marked ? .semibold : .regular)
          Image(systemName: "checkmark").glyph(14).foregroundStyle(sea).opacity(marked ? 1 : 0)
        }
      }.frame(minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(marked ? .isSelected : [])
  }

  private var graph: some View {
    let i = selected
    return VStack(alignment: .leading, spacing: 13) {
      HStack(alignment: .firstTextBaseline) {
        Text(amount(i)).font(.title).monospacedDigit().minimumScaleFactor(0.65)
        Spacer()
        Text(panel.items[i].label).font(.subheadline).foregroundStyle(Ink.secondary)
      }
      Chart {
        ForEach(panel.items.indices, id: \.self) { n in
          if let y = panel.items[n].value {
            LineMark(x: .value("Position", n), y: .value(panel.unit, y)).foregroundStyle(sea)
            PointMark(x: .value("Position", n), y: .value(panel.unit, y))
              .foregroundStyle(n == i ? Color.white : Ink.secondary).symbolSize(n == i ? 80 : 32)
              .accessibilityLabel(panel.items[n].label).accessibilityValue(amount(n))
          }
        }
      }.chartXAxis {
        AxisMarks(values: axisLabels) { value in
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
