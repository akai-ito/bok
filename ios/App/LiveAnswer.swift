import SwiftUI

struct LiveAnswer: Decodable, Equatable, Sendable {
  let id: UUID
  let script: String
  let source: String
  let complete: Bool
}

@MainActor final class AnswerEdits {
  nonisolated private static let prefix = "answer.edits."
  // Keep completed native views when returning to a chat. A cached drawing
  // has no running worker or WebKit page once the row goes off screen.
  private var drawings: [UUID: (thread: String?, program: AnswerProgram)] = [:]
  private var recentDrawings: [UUID] = []
  func drawing(_ id: UUID, thread: String?) -> AnswerProgram {
    if let saved = drawings[id], saved.thread == thread { return saved.program }
    let program = AnswerProgram()
    drawings[id] = (thread, program)
    recentDrawings.removeAll { $0 == id }
    recentDrawings.append(id)
    while recentDrawings.count > 32 { drawings[recentDrawings.removeFirst()] = nil }
    return program
  }

  // Copy and save the visible values, never the generated program.
  func readable(_ turn: Exchange) -> String {
    guard turn.canvas != nil, let tree = drawings[turn.id]?.program.tree else { return turn.readable }
    var lines = [turn.readable]
    func append(_ node: AnswerProgram.Element) {
      var label = node.text
      if let checked = node.checked {
        label = (checked ? "☑ " : "☐ ") + label
      } else if node.readout != nil || node.value != nil {
        label += " " + node.formattedAmount
      } else if let selection = node.selection {
        label += " " + selection
      }
      lines.append(label.trimmingCharacters(in: .whitespaces))
      if let headers = node.headers { lines.append(headers.joined(separator: " · ")) }
      for row in node.rows ?? [] { lines.append(row.joined(separator: " · ")) }
      for (name, value) in zip(node.labels ?? [], node.values ?? []) {
        lines.append(name + " " + value.formatted())
      }
      for child in node.children { append(child) }
    }
    append(tree)
    return lines.filter { !$0.isEmpty }.joined(separator: "\n")
  }

  private var transient: [UUID: String] = [:]
  private struct Saved: Codable {
    var recent: [UUID] = []
    var states: [UUID: String] = [:]
    init() {}
    init(_ thread: String) {
      if let data = UserDefaults.standard.data(forKey: AnswerEdits.prefix + thread),
        let decoded = try? JSONDecoder().decode(Self.self, from: data)
      {
        self = decoded
      }
    }
  }
  func state(_ id: UUID, thread: String?) -> String {
    if let thread { return Saved(thread).states[id] ?? "{}" }
    return transient[id] ?? "{}"
  }
  func store(_ values: String, id: UUID, thread: String?) {
    guard let thread else {
      transient[id] = values
      return
    }
    var saved = Saved(thread)
    saved.recent.removeAll { $0 == id }
    saved.recent.append(id)
    saved.states[id] = values
    while saved.recent.count > 100 { saved.states[saved.recent.removeFirst()] = nil }
    UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: Self.prefix + thread)
  }
  func payload(_ thread: String?, history: [Exchange]) -> [String: String]? {
    let latest = history.last { $0.canvas != nil }
    guard let id = latest?.canvas?.id ?? thread.flatMap({ Saved($0).recent.last }) else {
      return nil
    }
    var values = state(id, thread: thread)
    if let latest, let answer = latest.canvas, answer.complete,
      let drawing = drawings[latest.id], drawing.thread == thread
    {
      values = drawing.program.followUp(values, script: answer.script)
    }
    var result = ["id": id.uuidString.lowercased(), "values": values]
    if thread == nil { result["source"] = latest?.canvas?.source }
    return result
  }
  func clearTemporary() {
    transient.removeAll()
    drawings = drawings.filter { $0.value.thread != nil }
  }
  func forget(_ thread: String) {
    drawings = drawings.filter { $0.value.thread != thread }
    UserDefaults.standard.removeObject(forKey: Self.prefix + thread)
  }
  func reset() {
    clearTemporary()
    drawings.removeAll()
    recentDrawings.removeAll()
    for key in UserDefaults.standard.dictionaryRepresentation().keys
    where key.hasPrefix(Self.prefix) {
      UserDefaults.standard.removeObject(forKey: key)
    }
  }
}

/// Mount a program once. More complete versions replace its code, retaining edits.
struct LiveAnswerView: View {
  let answer: LiveAnswer
  let thread: String?
  @Environment(Session.self) private var session
  @State private var program: AnswerProgram
  @State private var visible = false

  init(answer: LiveAnswer, thread: String?, program: AnswerProgram) {
    self.answer = answer
    self.thread = thread
    _program = State(initialValue: program)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      if let tree = program.tree {
        AnswerElement(node: tree, program: program)
      }
      if let problem = program.problem {
        Text(problem).font(TypeStyle.detail).foregroundStyle(Ink.warning)
      } else if program.tree == nil {
        WorkingLabel(title: "Drawing…")
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
      .onChange(of: answer, initial: true) { _, answer in
        let thread = self.thread
        let owner = answer.id
        let account = session.account
        let store = session
        program.onEdit = { [weak session = store, weak program = program] values in
          guard let session, session.account == account else { return }
          session.edits.store(values, id: owner, thread: thread)
          if let call = session.liveVoice, call.thread == thread {
            let current = program?.followUp(values, script: answer.script) ?? values
            call.syncEdits(id: owner, values: current)
          }
        }
        program.present(answer.script, state: session.edits.state(owner, thread: thread))
        program.setVisible(visible || !answer.complete)
      }
      .onScrollVisibilityChange(threshold: 0.01) { showing in
        visible = showing
        program.setVisible(showing || !answer.complete)
      }
      .onDisappear { program.setVisible(false) }
  }
}
