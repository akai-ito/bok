import Foundation

public struct DraftFile: Identifiable, Codable, Sendable, Equatable {
  public static let maxCount = 6
  public static let maxMiB = 18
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
  public fileprivate(set) var model: String?
  public fileprivate(set) var effort: String?
  public var replyTo: Source? { isReply ? attachment : nil }
  public var isEmpty: Bool { text.isEmpty && attachment == nil && uploads.isEmpty }
  public var question: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
  public var isTooLong: Bool { question.unicodeScalars.count > 12_000 }
  public var canSend: Bool { !question.isEmpty && !isTooLong }
}

/// Value semantics only. No storage, I/O, current date, UIKit, haptics or navigation.
public struct DraftBook<Source: Sendable>: Sendable {
  public typealias Draft = MessageDraft<Source>
  private struct Proposal: Sendable {
    let id: String
    let original: Draft
  }
  private struct Page: Sendable {
    var draft = Draft()
    var proposal: Proposal?
  }
  private var page = Page()
  private var freshQuestions = [Page]()
  private var replies = [String: Draft]()

  public init() {}
  public var current: Draft { page.draft }
  public var suggestionID: String? { page.proposal?.id }
  public var model: String? {
    get { current.model }
    set {
      if current.model != newValue { page.draft.effort = nil }
      page.draft.model = newValue
    }
  }
  public var effort: String? {
    get { current.effort }
    set { page.draft.effort = newValue }
  }
  public var text: String {
    get { page.draft.text }
    set {
      page.draft.text = newValue
      if page.draft.dictated && newValue.allSatisfy(\.isWhitespace) { page.draft.dictated = false }
    }
  }

  public mutating func markDictated() {
    page.draft.dictated = !page.draft.question.isEmpty
  }

  public mutating func attach(_ source: Source?, forReply: Bool = false) {
    guard !forReply || (!page.draft.temporary && source != nil) else { return }
    page.draft.attachment = source
    page.draft.isReply = forReply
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
      page.draft.uploads.append(file)
    }
    return true
  }

  public mutating func removeFile(_ id: UUID) {
    page.draft.uploads.removeAll { $0.id == id }
  }

  public mutating func togglePrivacy() {
    if !current.isReply { page.draft.temporary.toggle() }
  }

  public mutating func suggest(id: String, text: String) {
    guard !current.isReply, !text.allSatisfy(\.isWhitespace) else { return }
    let original = page.proposal?.original ?? current
    page = Page(
      draft: .init(
        text: text, temporary: current.temporary, model: current.model, effort: current.effort),
      proposal: .init(id: id, original: original))
  }

  public mutating func discardSuggestion() {
    if let original = page.proposal?.original { page = Page(draft: original) }
  }

  private mutating func preserveOriginal() {
    if let old = page.proposal?.original, !old.temporary && !old.isEmpty {
      freshQuestions.append(Page(draft: old))
    }
  }

  /// The only point that hands a draft to a stream. The caller can restore it
  /// after cancellation. A new question may already be in progress by then.
  public mutating func submit() -> Draft? {
    guard current.canSend else { return nil }
    let value = current
    preserveOriginal()
    page = Page(draft: .init(temporary: value.temporary))
    return value
  }

  public mutating func recover(_ draft: Draft, inBackground thread: String? = nil) {
    if let thread {
      if !draft.temporary && replies[thread] == nil { replies[thread] = draft }
    } else if current.isEmpty && current.temporary == draft.temporary && page.proposal == nil {
      page = Page(draft: draft)
    }
  }

  /// Leaving a page parks the prompt until resume selects it again.
  /// An ordinary page can hold a preview of an earlier Temporary question.
  /// Strip the latter before storing the page, even if the preview was edited.
  public mutating func leave(thread: String?) {
    if current.temporary {
      preserveOriginal()
    } else if let thread {
      replies[thread] = current.isEmpty ? nil : current
    } else if !current.isEmpty || page.proposal != nil {
      if let proposal = page.proposal, proposal.original.temporary {
        page.proposal = Proposal(id: proposal.id, original: Draft())
      }
      freshQuestions.append(page)
    }
    page = Page()
  }

  public mutating func resume(thread: String? = nil) {
    guard current.isEmpty, !current.temporary, page.proposal == nil else { return }
    if let thread {
      if let saved = replies.removeValue(forKey: thread) { page = Page(draft: saved) }
    } else if let saved = freshQuestions.popLast() {
      page = saved
    }
  }
}
