import Foundation

public struct SteerMessage: Codable, Identifiable, Equatable, Sendable {
  public let id: UUID
  public let text: String
}

/// One chat's unsent follow-ups. A steer stays queued until acknowledged by
/// the running turn. Only ordinary follow-ups start a new turn.
public struct FollowUps<Source: Sendable>: Sendable {
  public struct Entry: Identifiable, Sendable {
    public let id: UUID
    public fileprivate(set) var draft: MessageDraft<Source>
  }

  public init() {}
  public private(set) var items: [Entry] = []
  private var submitting: Entry?
  public var isEmpty: Bool { items.isEmpty && submitting == nil }
  public private(set) var steering: UUID?
  public var paused = false
  public var editing = false
  public var next: Entry? {
    guard !paused, !editing, steering == nil, submitting == nil else { return nil }
    return items.first
  }

  @discardableResult
  public mutating func append(_ draft: MessageDraft<Source>) -> UUID {
    let entry = Entry(id: UUID(), draft: draft)
    items.append(entry)
    return entry.id
  }

  public mutating func remove(_ id: UUID) {
    guard steering != id else { return }
    items.removeAll { $0.id == id }
    if items.isEmpty { paused = false }
  }

  public mutating func edit(_ id: UUID, text: String) {
    guard steering != id, let index = items.firstIndex(where: { $0.id == id }) else { return }
    var draft = items[index].draft
    draft.text = text
    if draft.canSend { items[index].draft = draft }
  }

  public mutating func beginSteer(_ id: UUID) -> SteerMessage? {
    guard !paused, steering == nil, submitting == nil,
      let draft = items.first(where: { $0.id == id })?.draft,
      draft.attachment == nil, draft.uploads.isEmpty, !draft.isReply, draft.canSend
    else { return nil }
    steering = id
    return SteerMessage(id: id, text: draft.question)
  }

  // A stream event can beat the HTTP response or arrive after a timeout.
  @discardableResult
  public mutating func acceptSteers(_ ids: Set<UUID>) -> Bool {
    guard items.contains(where: { ids.contains($0.id) }) else { return false }
    if let steering, ids.contains(steering) { self.steering = nil }
    items.removeAll { ids.contains($0.id) }
    if items.isEmpty { paused = false }
    return true
  }

  @discardableResult
  public mutating func failSteer(_ id: UUID) -> Bool {
    guard steering == id else { return false }
    steering = nil
    paused = true
    return true
  }

  /// Hide the outgoing entry from editing, but keep it on disk until the server accepts its ID.
  public mutating func beginSubmission(_ id: UUID) {
    guard next?.id == id else { return }
    submitting = items.removeFirst()
  }

  @discardableResult
  public mutating func finishSubmission(_ id: UUID, accepted: Bool) -> Bool {
    guard let entry = submitting, entry.id == id else { return false }
    submitting = nil
    if !accepted {
      items.insert(entry, at: 0)
      paused = true
    }
    return true
  }

  // Library sources stay references. A queued device file needs its bytes until accepted.
  private struct Saved: Codable {
    let id: UUID
    let text: String
    let provider, model, effort, attachmentID, attachmentTitle: String?
    let uploads: [DraftFile]
    let isReply: Bool
  }

  public func archive(attachment: (Source) -> (id: String, title: String)) throws -> Data? {
    let entries = [submitting].compactMap { $0 } + items
    let saved = entries.filter { !$0.draft.temporary }.map { entry in
      let draft = entry.draft
      let file = draft.attachment.map(attachment)
      return Saved(
        id: entry.id, text: draft.text, provider: draft.provider, model: draft.model,
        effort: draft.effort, attachmentID: file?.id, attachmentTitle: file?.title,
        uploads: draft.uploads, isReply: draft.isReply)
    }
    return saved.isEmpty ? nil : try JSONEncoder().encode(saved)
  }

  public init(restoring data: Data, seen: Set<UUID>, attachment: (String, String) -> Source) throws {
    let saved = try JSONDecoder().decode([Saved].self, from: data)
    for entry in saved where !seen.contains(entry.id) {
      let file = entry.attachmentID.map { attachment($0, entry.attachmentTitle ?? "") }
      let draft = MessageDraft<Source>(
        text: entry.text, attachment: file, uploads: entry.uploads, isReply: entry.isReply, temporary: false,
        provider: entry.provider, model: entry.model, effort: entry.effort)
      items.append(Entry(id: entry.id, draft: draft))
    }
    paused = !items.isEmpty
  }
}
