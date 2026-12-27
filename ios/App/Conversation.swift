import Charts
import SwiftUI

struct Composer: View {
  @Environment(Session.self) var m
  @FocusState private var focus: Bool
  var body: some View {
    @Bindable var m = m
    VStack(spacing: 4) {
      if let item = m.attachment {
        HStack {
          Label(item.title, systemImage: "paperclip").lineLimit(1)
          Spacer()
          Button("Remove", systemImage: "xmark") {
            m.attachment = nil
            m.draftFor = nil
          }.labelStyle(.iconOnly)
        }.padding(.horizontal, 15).padding(.top, 12).font(.subheadline)
      }
      HStack(alignment: .bottom, spacing: 6) {
        if !focus { attach }
        TextField(
          m.turns.isEmpty ? "Ask anything" : "Send a message", text: $m.input, axis: .vertical
        )
        .focused($focus).lineLimit(1...6).multilineTextAlignment(
          focus || !m.input.isEmpty ? .leading : .center
        )
        .padding(.leading, focus ? 14 : 0).padding(.vertical, 11)
        .accessibilityIdentifier("Composer")
        if !focus { send }
      }
      if focus {
        HStack(spacing: 4) {
          attach
          Menu {
            Picker("Answer with", selection: $m.mode) {
              Text("Automatic").tag("auto")
              Text("Codex").tag("codex")
              Text("Codex with web search").tag("web")
              Text("Studio").tag("studio")
            }
          } label: {
            HStack(spacing: 6) {
              Text(m.mode == "auto" ? "Automatic" : m.mode.capitalized)
              Image(systemName: "chevron.down").glyph(10)
            }.font(.subheadline)
          }
          Spacer()
          Button {
            focus = false
          } label: {
            Image(systemName: "keyboard.chevron.compact.down").frame(width: 42, height: 44)
          }.accessibilityLabel("Hide keyboard")
          send
        }
      }
    }.padding(.horizontal, 2).padding(.bottom, focus ? 4 : 0).glass(24, rest: m.turns.isEmpty)
      .onChange(of: focus) { _, new in m.composerFocused = new }
      .onChange(of: m.composerFocused, initial: true) { _, new in focus = new }
      .onDisappear { m.composerFocused = false }
  }
  private var attach: some View {
    Button {
      focus = false
      m.sheet = .attach
    } label: {
      Image(systemName: "plus").glyph(19).frame(width: 44, height: 44)
    }.accessibilityLabel("Attach")
  }
  private var send: some View {
    Button {
      if m.busy {
        m.stop()
      } else if m.input.isEmpty {
        focus = true
      } else {
        focus = false
        m.send()
      }
    } label: {
      Image(
        systemName: m.busy
          ? "stop.fill" : m.input.isEmpty ? "arrow.up.circle" : "arrow.up.circle.fill"
      )
      .glyph(m.busy ? 16 : 27).opacity(m.input.isEmpty && !m.busy ? 0.55 : 1).frame(
        width: 44, height: 44)
    }.accessibilityLabel(m.busy ? "Stop" : "Send")
  }
}
struct Conversation: View {
  @Environment(Session.self) var m
  @State private var pinned = true
  @State private var copied: UUID?
  @State private var position = ScrollPosition(edge: .bottom)
  @State private var following = true
  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 28) {
        ForEach(m.turns) { turn in
          VStack(alignment: .leading, spacing: 15) {
            Text(turn.question).padding(.horizontal, 16).padding(.vertical, 11)
              .background(Color(0x004668), in: .rect(cornerRadius: 23))
              .padding(.leading, 42).frame(maxWidth: .infinity, alignment: .trailing)
            if !turn.tools.isEmpty {
              ForEach(turn.tools.indices, id: \.self) { i in
                let e = turn.tools[i]
                Label(
                  e.label ?? "Tool",
                  systemImage: e.state == "started" ? "circle.dotted" : "checkmark.circle"
                )
                .font(.footnote).foregroundStyle(Ink.secondary)
              }
            }
            if turn.answer.isEmpty && m.busy && m.turns.last?.id == turn.id {
              ProgressView().controlSize(.small)
            }
            if !turn.answer.isEmpty {
              Text(
                (try? AttributedString(
                  markdown: turn.answer,
                  options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                  ?? AttributedString(turn.answer)
              )
              .lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let panel = turn.panel { Interactive(panel: panel) }
            if let notice = turn.notice { Text(notice).font(.footnote).foregroundStyle(.orange) }
            if turn.draft != nil {
              Button("Review draft") { m.sheet = .draft }.buttonStyle(.glass)
            }
            if turn.elapsed != nil {
              HStack(spacing: 23) {
                Button {
                  UIPasteboard.general.string = turn.answer
                  copied = turn.id
                } label: {
                  Image(systemName: copied == turn.id ? "checkmark" : "square.on.square")
                }.accessibilityLabel("Copy")
                ShareLink(item: turn.answer) { Image(systemName: "square.and.arrow.up") }
                if !m.temporary {
                  Button {
                    Task {
                      do {
                        let data = try JSONEncoder().encode([
                          "title": String(turn.question.prefix(150)), "body": turn.answer,
                          "source": "Conversation",
                        ])
                        guard let c = m.connection else { return }
                        let _: Item = try await c.fetch("notes/saved", method: "POST", json: data)
                        m.sheet = .saved
                      } catch { m.warning = error.localizedDescription }
                    }
                  } label: {
                    Image(systemName: "bookmark")
                  }.accessibilityLabel("Save")
                }
                Spacer()
                Menu {
                  Text(turn.model ?? "Model")
                  if let usage = turn.usage {
                    Text("\(usage.input ?? 0) in · \(usage.output ?? 0) out")
                  }
                  if let elapsed = turn.elapsed { Text("\(elapsed,specifier:"%.1f") seconds") }
                } label: {
                  Image(systemName: "info.circle")
                }
              }.foregroundStyle(Ink.secondary).font(.subheadline)
            }
          }
        }
      }.padding(.horizontal, 21).padding(.top, 66).padding(.bottom, m.composerFocused ? 118 : 146)
    }.scrollPosition($position)
      .onScrollGeometryChange(for: Bool.self) { g in
        g.contentSize.height - g.visibleRect.maxY < 50
      } action: { _, end in
        pinned = end
        if end { following = true }
      }
      .onScrollPhaseChange { _, phase in if phase == .interacting { following = false } }
      .onChange(of: m.turns.last?.answer) { _, _ in
        if following { position.scrollTo(edge: .bottom) }
      }
      .onChange(of: m.turns.last?.id) { _, _ in
        following = true
        position.scrollTo(edge: .bottom)
      }
      .onChange(of: m.busy) { _, _ in if following { position.scrollTo(edge: .bottom) } }
      .scrollDismissesKeyboard(.interactively)
      .sensoryFeedback(.success, trigger: copied)
      .overlay(alignment: .bottom) {
        if !pinned && !following {
          Button {
            withAnimation {
              position.scrollTo(edge: .bottom)
              following = true
            }
          } label: {
            Image(systemName: "arrow.down").roundGlass()
          }.padding(.bottom, 126).accessibilityLabel("Jump to latest")
        }
      }
  }
}

struct Interactive: View {
  let panel: Panel
  @State private var index: Int?
  @State private var checked = Set<Int>()
  @State private var showTable = false
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(panel.title).font(.headline)
        Spacer()
        if panel.kind == "chart" {
          Button {
            showTable.toggle()
          } label: {
            Image(systemName: showTable ? "chart.xyaxis.line" : "tablecells")
          }.accessibilityLabel("Toggle table")
        }
      }
      if panel.kind == "chart" && !showTable && !panel.items.isEmpty {
        let i = min(max(index ?? panel.items.count - 1, 0), panel.items.count - 1)
        HStack(alignment: .firstTextBaseline) {
          Text((panel.items[i].value ?? 0).formatted() + " " + panel.unit).font(.title)
            .monospacedDigit()
          Spacer()
          Text(panel.items[i].label).foregroundStyle(Ink.secondary)
        }
        Chart {
          ForEach(panel.items.indices, id: \.self) { n in
            if let y = panel.items[n].value {
              LineMark(x: .value("Position", n), y: .value(panel.unit, y)).foregroundStyle(sea)
              PointMark(x: .value("Position", n), y: .value(panel.unit, y)).foregroundStyle(
                n == i ? Color.white : sea
              )
              .symbolSize(n == i ? 80 : 32)
            }
          }
        }.chartXAxis {
          AxisMarks(values: Array(panel.items.indices)) { value in
            if let j = value.as(Int.self), panel.items.indices.contains(j) {
              AxisValueLabel { Text(panel.items[j].label) }
            }
          }
        }.chartXScale(range: .plotDimension(startPadding: 22, endPadding: 22))
          .chartYAxis { AxisMarks(position: .leading) }
          .chartXSelection(value: $index).frame(height: 164).sensoryFeedback(
            .selection, trigger: index)
      } else {
        ForEach(panel.items.indices, id: \.self) { i in
          let point = panel.items[i]
          if panel.kind == "list" {
            Button {
              if !checked.insert(i).inserted { checked.remove(i) }
            } label: {
              Label(
                point.label, systemImage: checked.contains(i) ? "checkmark.circle.fill" : "circle"
              )
              .strikethrough(checked.contains(i)).multilineTextAlignment(.leading)
            }
          } else {
            LabeledContent(point.label, value: (point.value ?? 0).formatted() + " " + panel.unit)
          }
        }
      }
    }.padding(18).tile()
  }
}
