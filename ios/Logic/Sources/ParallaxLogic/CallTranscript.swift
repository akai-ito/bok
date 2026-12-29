import Foundation

public protocol CallTurn: Identifiable where ID == UUID {
  var answer: String { get set }
  var interrupted: Bool { get set }
}

/// A call owns its thread for its entire lifetime. The selected conversation is
/// only a presentation choice. The server can update earlier tool results after
/// a newer utterance has already started.
public struct CallTranscript: Sendable {
  public let thread: String
  public private(set) var turn: UUID?
  public private(set) var partial = ""
  private var fragment = ""
  public var speaking: Bool { !fragment.isEmpty }

  public init(thread: String) {
    self.thread = thread
  }

  public mutating func delta<T: CallTurn>(
    role: String, text: String, turnID: UUID? = nil, in history: inout [T]
  ) {
    if role == "user" {
      partial = String((partial + text).suffix(160))
    } else if role == "assistant", !text.isEmpty {
      if let turnID, turnID != turn { return }
      if let turn, let i = history.lastIndex(where: { $0.id == turn }) {
        if fragment.isEmpty && !history[i].answer.isEmpty { history[i].answer += "\n\n" }
        history[i].answer += text
      }
      fragment += text
    }
  }

  /// Returns true only on insertion. Subsequent snapshots replace the same row.
  @discardableResult
  public mutating func receive<T: CallTurn>(
    _ row: T, role: String?, in history: inout [T]
  ) -> Bool {
    let index = history.lastIndex(where: { $0.id == row.id })
    var saved = row
    if index == nil {
      if turn != nil {
        finish(in: &history)
        fragment = ""
      }
      turn = row.id
    }
    if row.id == turn {
      if role == "user" { partial = "" }
      if role == "assistant" { fragment = "" }
      if !fragment.isEmpty {
        saved.answer += (saved.answer.isEmpty ? "" : "\n\n") + fragment
      }
      // An unanswered live utterance is still in progress until we move on.
      saved.interrupted = false
    }
    if let index {
      history[index] = saved
      return false
    }
    history.append(saved)
    return true
  }

  public func finish<T: CallTurn>(in history: inout [T]) {
    guard let turn, let i = history.lastIndex(where: { $0.id == turn }) else { return }
    if history[i].answer.isEmpty || !fragment.isEmpty { history[i].interrupted = true }
  }
}
