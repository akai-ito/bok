import SwiftUI

struct LiveAnswer: Decodable, Equatable, Sendable {
  let id: UUID
  let script: String
  let source: String
  let complete: Bool
}

@MainActor final class AnswerEdits {
  nonisolated private static let prefix = "answer.edits."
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
  func payload(_ thread: String, history: [Exchange]) -> [String: String]? {
    let saved = Saved(thread)
    guard let id = history.reversed().compactMap({ $0.canvas?.id }).first ?? saved.recent.last
    else { return nil }
    return ["id": id.uuidString.lowercased(), "values": saved.states[id] ?? "{}"]
  }
  func clearTemporary() { transient.removeAll() }
  func forget(_ thread: String) { UserDefaults.standard.removeObject(forKey: Self.prefix + thread) }
  func reset() {
    clearTemporary()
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
  @State private var program = AnswerProgram()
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
      .onChange(of: answer.script, initial: true) { old, script in
        if old != script {
          program.revise(script)
          return
        }
        let owner = answer.id
        let account = session.account
        let store = session
        program.onEdit = { [weak session = store] values in
          guard let session, session.account == account else { return }
          session.edits.store(values, id: owner, thread: thread)
          if let call = session.liveVoice, call.thread == thread {
            call.syncEdits(id: owner, values: values)
          }
        }
        program.load(script, state: session.edits.state(owner, thread: thread))
      }
      .onDisappear {
        program.onEdit = nil
        program.stop()
      }
  }
}
