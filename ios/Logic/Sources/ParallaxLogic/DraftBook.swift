import Foundation

public struct DraftFile: Identifiable, Codable, Sendable, Equatable {
  public static let maxCount = 24
  public static let maxMiB = 100
  public static let maxBytes = maxMiB * 1024 * 1024
  public let id: UUID
  public fileprivate(set) var name: String
  public let data: Data

  public init(name: String, data: Data) {
    self.id = UUID()
    self.name = name
    self.data = data
  }
}

/// A source is either context for a question or the mail being answered. The
/// latter must be the displayed attachment and can never be temporary.
public struct MessageDraft<Source: Sendable>: Sendable {
  public var text = ""
  public fileprivate(set) var dictated = false
  public fileprivate(set) var attachment: Source?
  public internal(set) var uploads: [DraftFile] = []
  public fileprivate(set) var isReply = false
  public fileprivate(set) var temporary = false
  public fileprivate(set) var provider: String?
  public fileprivate(set) var model: String?
  public fileprivate(set) var effort: String?
  public var replyTo: Source? { isReply ? attachment : nil }
  public var isEmpty: Bool { text.isEmpty && attachment == nil && uploads.isEmpty }
  public var question: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
  public var isTooLong: Bool { question.unicodeScalars.count > 12_000 }
  public var canSend: Bool { !question.isEmpty && !isTooLong }
}

public struct DraftBook<Source: Sendable>: Sendable {
  public typealias Draft = MessageDraft<Source>
  public private(set) var current = Draft()
  private var freshQuestions = [Draft]()
  private var replies = [String: Draft]()

  public init() {}
  public var provider: String? {
    get { current.provider }
    set {
      if current.provider != newValue {
        current.model = nil
        current.effort = nil
        current.provider = newValue
      }
    }
  }
  public var model: String? {
    get { current.model }
    set {
      if current.model != newValue { current.effort = nil }
      current.model = newValue
    }
  }
  public var effort: String? {
    get { current.effort }
    set { current.effort = newValue }
  }
  public var text: String {
    get { current.text }
    set {
      current.text = newValue
      if current.dictated && newValue.allSatisfy(\.isWhitespace) { current.dictated = false }
    }
  }

  public mutating func markDictated() {
    current.dictated = !current.question.isEmpty
  }

  public mutating func attach(_ source: Source?, forReply: Bool = false) {
    guard !forReply || (!current.temporary && source != nil) else { return }
    current.attachment = source
    current.isReply = forReply
  }

  public mutating func addFiles(_ files: [DraftFile]) -> Bool {
    let all = current.uploads + files
    guard all.count <= DraftFile.maxCount, all.allSatisfy({ !$0.data.isEmpty }),
      all.reduce(0, { $0 + $1.data.count }) <= DraftFile.maxBytes
    else { return false }
    var names = Set(current.uploads.map { $0.name.lowercased() })
    for var file in files {
      let original = file.name as NSString
      var index = 1
      while !names.insert(file.name.lowercased()).inserted {
        index += 1
        file.name = original.deletingPathExtension + " \(index)"
        if !original.pathExtension.isEmpty { file.name += "." + original.pathExtension }
      }
      current.uploads.append(file)
    }
    return true
  }

  public mutating func removeFile(_ id: UUID) {
    current.uploads.removeAll { $0.id == id }
  }

  public mutating func togglePrivacy() {
    if !current.isReply { current.temporary.toggle() }
  }

  /// Keep the outgoing draft for recovery without blocking new typing.
  public mutating func submit() -> Draft? {
    guard current.canSend else { return nil }
    let value = current
    current = Draft(temporary: value.temporary)
    return value
  }

  public mutating func recover(_ draft: Draft, inBackground thread: String? = nil) {
    if let thread {
      if !draft.temporary && replies[thread] == nil { replies[thread] = draft }
    } else if current.isEmpty && current.temporary == draft.temporary {
      current = draft
    }
  }

  public mutating func leave(thread: String?) {
    defer { current = Draft() }
    guard !current.temporary else { return }
    if let thread {
      replies[thread] = current.isEmpty ? nil : current
    } else if !current.isEmpty {
      freshQuestions.append(current)
    }
  }

  public mutating func remove(thread: String) { replies[thread] = nil }

  /// A silent call can end before the new conversation exists on the server.
  public mutating func releaseUnsent(thread: String) {
    if let draft = replies.removeValue(forKey: thread) { freshQuestions.append(draft) }
  }

  /// Only an acknowledged send can clear its draft. The user may have switched
  /// chats or continued editing while the receipt crossed the network.
  public mutating func acceptCallText(_ text: String, inBackground thread: String? = nil) {
    if let thread {
      guard replies[thread]?.text == text else { return }
      replies[thread]?.text = ""
      replies[thread]?.dictated = false
      if replies[thread]?.isEmpty == true { replies[thread] = nil }
    } else if current.text == text {
      self.text = ""
    }
  }

  public mutating func resume(thread: String? = nil) {
    guard current.isEmpty, !current.temporary else { return }
    if let thread {
      if let saved = replies.removeValue(forKey: thread) { current = saved }
    } else if let saved = freshQuestions.popLast() {
      current = saved
    }
  }
}
