import OpenUI
import OpenUIIntelligentUI
import SwiftUI

private struct LabAnswer: Codable, Sendable {
  let source, script, model: String
  let seconds: Double
}

private struct LabExample: Decodable {
  let title, prompt: String
  let codex, studio: [String: LabAnswer]

  static let all: [LabExample] = {
    guard let url = Bundle.main.url(forResource: "AnswerExamples", withExtension: "json"),
      let data = try? Data(contentsOf: url),
      let examples = try? JSONDecoder().decode([LabExample].self, from: data)
    else { return [] }
    return examples
  }()
}

private enum LabFormat: String, CaseIterable {
  case openui, jsx
  var title: String { self == .openui ? "OpenUI" : "JSX" }
}

private enum LabModel: String, CaseIterable {
  case codex, studio
  var title: String { self == .codex ? "Codex" : "Qwen" }
}

private struct LabInput: Encodable {
  let kind, provider, prompt, prior, values: String
}

@MainActor @Observable private final class LabSide {
  let format: LabFormat
  var id = UUID()
  var answer: LabAnswer?
  var warning: String?
  var loading = false
  var bindings = OpenUIState([:])
  let program = AnswerProgram()
  private var job: Task<Void, Never>?

  init(_ format: LabFormat) { self.format = format }

  var state: String { format == .openui ? bindings.json : program.values }

  func stop() {
    job?.cancel()
    job = nil
    id = UUID()
    loading = false
    program.stop()
  }

  func cancelGeneration() {
    guard loading else { return }
    stop()
    warning = "Comparison stopped. Your prompt is available to edit."
  }

  func show(_ next: LabAnswer?) {
    stop()
    warning = nil
    bindings = OpenUIState([:])
    answer = next
    if let next, format == .jsx { program.load(next.script) }
  }

  func run(_ prompt: String, model: LabModel, continuing: Bool, connection: Connection) {
    let input = LabInput(
      kind: format.rawValue, provider: model.rawValue, prompt: prompt,
      prior: continuing ? answer?.source ?? "" : "", values: continuing ? state : "")
    show(nil)
    loading = true
    job = Task { [weak self, id] in
      do {
        let data = try JSONEncoder().encode(input)
        let request = try connection.request("visual-lab", "POST", data)
        let (bytes, response) = try await Connection.session.data(for: request)
        try Task.checkCancellation()
        if let http = response as? HTTPURLResponse {
          if http.statusCode == 422 {
            throw Failure("This answer couldn’t run. Try a simpler prompt or generate again.")
          }
          if http.statusCode == 502 {
            throw Failure("The model or compiler didn’t finish. Try again.")
          }
        }
        try connection.check(response)
        let result = try JSONDecoder().decode(LabAnswer.self, from: bytes)
        if self?.id == id { self?.show(result) }
      } catch {
        guard let self, self.id == id else { return }
        self.warning = error.localizedDescription
        self.loading = false
      }
    }
  }
}

struct AnswerLab: View {
  @Environment(\.dismiss) private var dismiss
  let connection: Connection?
  @State private var open = LabSide(.openui)
  @State private var jsx = LabSide(.jsx)
  @State private var selected = LabFormat.openui
  @State private var model = LabModel.codex
  @State private var prompt = ""
  @State private var draft = ""
  @State private var example: LabExample?
  @State private var followUp = false
  @State private var details = false
  @FocusState private var editing: Bool

  private var side: LabSide { selected == .openui ? open : jsx }
  private var busy: Bool { open.loading || jsx.loading }
  private var canContinue: Bool {
    !busy && open.answer != nil && jsx.answer != nil && jsx.program.tree != nil
      && jsx.program.problem == nil && open.warning == nil
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        Picker("Answer format", selection: $selected) {
          ForEach(LabFormat.allCases, id: \.self) { format in
            Text(format.title).tag(format)
          }
        }.pickerStyle(.segmented).padding(.horizontal, Measure.gutter).padding(.vertical, 10)
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            header
            Divider()
            result
          }.padding(.horizontal, Measure.gutter).padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.scrollDismissesKeyboard(.interactively)
        if connection != nil {
          composer
        } else {
          Text("Offline examples · Connect in Settings to ask both")
            .font(.caption).foregroundStyle(Ink.secondary).padding(.vertical, 10)
        }
      }
      .background(Ink.canvas).navigationTitle("Answer Lab").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
        ToolbarItem(placement: .primaryAction) { options }
      }
      .sensoryFeedback(Feedback.selection, trigger: selected)
      .sensoryFeedback(Feedback.selection, trigger: model)
      .sensoryFeedback(trigger: example?.title) { old, new in
        old != nil && new != nil ? Feedback.selection : nil
      }
      .sensoryFeedback(Feedback.layer, trigger: details)
      .onAppear {
        if prompt.isEmpty, let first = LabExample.all.first { replay(first) }
      }
      .onDisappear {
        open.stop()
        jsx.stop()
      }
    }.presentationDragIndicator(.visible)
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 12) {
      ScrollView(.horizontal) {
        HStack(spacing: 18) {
          ForEach(LabExample.all, id: \.title) { item in
            Button {
              replay(item)
            } label: {
              Text(item.title).font(.subheadline.weight(.medium))
                .foregroundStyle(example?.title == item.title ? Ink.accent : Ink.secondary)
                .frame(minHeight: Measure.hit)
            }.accessibilityLabel("Example " + item.title)
              .accessibilityAddTraits(example?.title == item.title ? .isSelected : [])
          }
        }
      }.scrollIndicators(.hidden)
      Text(verbatim: prompt).font(.callout).foregroundStyle(Ink.primary).fixedSize(
        horizontal: false, vertical: true)
      HStack(spacing: 6) {
        Text(example == nil ? model.title : "Recorded · " + model.title)
        if let answer = side.answer {
          Text("·")
          Text(answer.seconds.formatted(.number.precision(.fractionLength(1))) + " s")
          Spacer()
          Button(details ? "Hide code" : "View code") { details.toggle() }
            .accessibilityIdentifier("Answer source").foregroundStyle(Ink.primary)
        }
      }.font(.caption).foregroundStyle(Ink.secondary)
      if details, let answer = side.answer {
        Text(verbatim: answer.model).font(.caption.monospaced())
        Text(verbatim: answer.source).font(.caption.monospaced()).textSelection(.enabled)
        Text("Current values").font(.caption.bold())
        Text(verbatim: side.state).font(.caption.monospaced()).textSelection(.enabled)
      }

    }
  }

  @ViewBuilder private var result: some View {
    if side.loading {
      HStack {
        ProgressView()
        Text("Making the " + selected.title + " answer…")
      }
      .foregroundStyle(Ink.secondary).padding(.vertical, 28)
    } else {
      if let warning = side.warning {
        Text(verbatim: warning).font(.callout).foregroundStyle(Ink.warning)
      }
      if let answer = side.answer, side.warning == nil {
        if selected == .openui {
          @Bindable var item = open
          OpenUIView(answer.source, isStreaming: false, state: $item.bindings)
            .openUILibrary(IntelligentUI.library)
            .onOpenUIError { errors in
              if let error = errors.first {
                item.warning = "OpenUI couldn’t finish this answer. " + error.message
              }
            }
            .onOpenUIAction { _ in item.warning = "External actions are off in Answer Lab." }
            .id(item.id)
        } else if let warning = jsx.program.problem {
          Text(verbatim: warning).foregroundStyle(Ink.warning)
        } else if let tree = jsx.program.tree {
          AnswerElement(node: tree, program: jsx.program)
        } else {
          ProgressView("Opening answer…")
        }
      }
    }
  }

  private var options: some View {
    Menu {
      Section(example == nil ? "Regenerate with" : "Model") {
        ForEach(LabModel.allCases, id: \.self) { choice in
          Button {
            guard choice != model else { return }
            model = choice
            if let example { replay(example) } else { compare(prompt, continuing: false) }
          } label: {
            if model == choice {
              Label(choice.title, systemImage: "checkmark")
            } else {
              Text(choice.title)
            }
          }.disabled(busy)
        }
      }
      Button("Reset both answers", systemImage: "arrow.counterclockwise") {
        open.show(open.answer)
        jsx.show(jsx.answer)
      }.disabled(busy || open.answer == nil && jsx.answer == nil)
      if connection != nil {
        Button("Generate both again", systemImage: "arrow.triangle.2.circlepath") {
          compare(prompt, continuing: false)
        }.disabled(busy || prompt.isEmpty)
        Button("Edit prompt", systemImage: "pencil") {
          draft = prompt
          followUp = false
          editing = true
        }
      }
    } label: {
      Image(systemName: "ellipsis")
    }
    .accessibilityLabel("Comparison options")
  }

  private var composer: some View {
    HStack(alignment: .bottom, spacing: 10) {
      if canContinue {
        Button {
          followUp.toggle()
        } label: {
          Text(followUp ? "Following up" : "Follow up")
            .font(.caption.weight(.medium)).fixedSize()
            .padding(.horizontal, 10).frame(minHeight: 44)
            .background(followUp ? Ink.selectedTab : Color.clear, in: Capsule())
        }.foregroundStyle(followUp ? Ink.accent : Ink.secondary)
          .accessibilityLabel("Use current answers and values")
          .accessibilityValue(followUp ? "On" : "Off")
      }
      TextField(
        followUp && canContinue ? "Change both…" : "Ask both…", text: $draft,
        axis: .vertical
      )
      .focused($editing).lineLimit(1...4).padding(.vertical, 11).accessibilityIdentifier(
        "Lab prompt")
      if busy {
        Button {
          open.cancelGeneration()
          jsx.cancelGeneration()
          if draft.isEmpty { draft = prompt }
        } label: {
          Image(systemName: "stop.circle.fill").font(.title).frame(width: 44, height: 44)
        }.accessibilityLabel("Stop comparison")
      } else {
        Button {
          let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
          compare(text, continuing: canContinue && followUp)
        } label: {
          Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 44, height: 44)
        }.disabled(
          draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.count > 4000
        )
        .accessibilityLabel("Send to both")
      }
    }.padding(.leading, canContinue ? 2 : 16).padding(.trailing, 3).padding(.vertical, 3)
      .background(Ink.surface, in: RoundedRectangle(cornerRadius: 25))
      .padding(.horizontal, Measure.gutter).padding(.vertical, 8)
  }

  private func replay(_ item: LabExample) {
    editing = false
    example = item
    details = false
    prompt = item.prompt
    followUp = false
    let pair = model == .codex ? item.codex : item.studio
    open.show(pair["openui"])
    jsx.show(pair["jsx"])
  }

  private func compare(_ text: String, continuing: Bool) {
    guard let connection, !text.isEmpty else { return }
    editing = false
    details = false
    prompt = text
    draft = ""
    followUp = false
    example = nil
    for item in [open, jsx] {
      item.run(text, model: model, continuing: continuing, connection: connection)
    }
  }
}
