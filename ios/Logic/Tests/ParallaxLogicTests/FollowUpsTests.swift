import Foundation
import ParallaxLogic
import Testing

@Test func queuedFollowUpsPreserveTheirOwnDraftSettings() throws {
  var book = DraftBook<String>()
  var queue = FollowUps<String>()
  book.provider = "codex"
  book.model = "one"
  book.effort = "high"
  book.attach("document")
  book.text = "Start"
  let firstDraft = book.submit()
  let first = queue.append(try #require(firstDraft))
  book.provider = "studio"
  book.text = "Second"
  let nextDraft = book.submit()
  let second = queue.append(try #require(nextDraft))
  book.text = "Still typing"
  queue.editing = true
  queue.edit(first, text: "Updated first")
  queue.edit(second, text: " \n")
  #expect(queue.next == nil)
  queue.editing = false
  let entry = try #require(queue.next)
  #expect(entry.draft.question == "Updated first")
  #expect(entry.draft.model == "one")
  #expect(entry.draft.effort == "high")
  #expect(entry.draft.attachment == "document")
  queue.remove(first)
  #expect(queue.next?.draft.provider == "studio")
  #expect(queue.next?.draft.question == "Second")
  #expect(book.text == "Still typing")
}

@Test func liveSteeringWaitsForAcknowledgementWithoutStartingAnotherTurn() throws {
  var book = DraftBook<String>()
  var queue = FollowUps<String>()
  book.text = "Later"
  let later = book.submit()
  let first = queue.append(try #require(later))
  book.text = "Correction"
  let correction = book.submit()
  let urgent = queue.append(try #require(correction))
  let message = queue.beginSteer(urgent)
  let sent = try #require(message)
  #expect(sent.id == urgent)
  #expect(sent.text == "Correction")
  let data = try JSONEncoder().encode(sent)
  #expect(try JSONDecoder().decode(SteerMessage.self, from: data) == sent)
  let second = queue.beginSteer(first)
  #expect(second == nil)
  queue.remove(urgent)
  queue.edit(urgent, text: "Changed before acknowledgement")
  queue.acceptSteers([UUID()])
  #expect(queue.steering == urgent)
  #expect(queue.next == nil)
  #expect(queue.items.last?.draft.text == "Correction")
  queue.acceptSteers([urgent])
  queue.failSteer(urgent)
  queue.acceptSteers([urgent])
  #expect(queue.steering == nil)
  #expect(queue.next?.id == first)
  #expect(queue.items.count == 1)
}

@Test func lateSteeringAcknowledgementDoesNotReplayOrUnpauseOtherMessages() throws {
  var book = DraftBook<String>()
  book.text = "Wait"
  var queue = FollowUps<String>()
  let draft = book.submit()
  let id = queue.append(try #require(draft))
  _ = queue.beginSteer(id)
  let other = queue.append(try #require(draft))
  queue.failSteer(id)
  #expect(queue.next == nil)
  #expect(queue.paused)
  #expect(queue.items.first?.id == id)
  let rejected = queue.beginSteer(other)
  #expect(rejected == nil)
  queue.acceptSteers([id])
  #expect(queue.items.first?.id == other)
  #expect(queue.next == nil)
  queue.remove(other)
  #expect(queue.isEmpty)
  #expect(!queue.paused)
}

@Test func attachmentsStayInQueueInsteadOfBecomingTextOnlySteers() throws {
  var book = DraftBook<String>()
  book.text = "Read this"
  book.attach("document")
  var queue = FollowUps<String>()
  let draft = book.submit()
  let id = queue.append(try #require(draft))
  let steer = queue.beginSteer(id)
  #expect(steer == nil)
  #expect(queue.next?.draft.attachment == "document")
}

@Test func restoredFollowUpsReconcileWithHistoryAndWaitForResume() throws {
  var book = DraftBook<String>()
  var queue = FollowUps<String>()
  book.text = "First"
  let firstDraft = book.submit()
  let first = queue.append(try #require(firstDraft))
  queue.beginSubmission(first)
  book.text = "Review this"
  book.provider = "codex"
  book.model = "example"
  book.effort = "high"
  book.attach("source")
  let secondDraft = book.submit()
  let second = queue.append(try #require(secondDraft))
  let data = try #require(queue.archive { ($0, "Title") })
  var restored = try FollowUps<String>(restoring: data, seen: [first]) { $0 + "-" + $1 }
  #expect(restored.items.count == 1)
  #expect(restored.next == nil)
  #expect(restored.paused)
  let allowed = restored.beginSteer(second)
  #expect(allowed == nil)
  restored.paused = false
  let entry = try #require(restored.next)
  #expect(entry.id == second)
  #expect(entry.draft.question == "Review this")
  #expect(entry.draft.attachment == "source-Title")
  #expect(entry.draft.provider == "codex")
  #expect(entry.draft.model == "example")
  #expect(entry.draft.effort == "high")
  let beforeStart = try FollowUps<String>(restoring: data, seen: []) { id, _ in id }
  #expect(beforeStart.items.map(\.id) == [first, second])
  #expect(beforeStart.paused)
}

@Test func queuedSteeringReconcilesWithAcceptedIdsAfterRelaunch() throws {
  var book = DraftBook<String>()
  book.text = "Correct the date"
  var queue = FollowUps<String>()
  let draft = book.submit()
  let id = queue.append(try #require(draft))
  _ = queue.beginSteer(id)
  let data = try #require(queue.archive { ($0, $0) })
  let accepted = try FollowUps<String>(restoring: data, seen: [id]) { id, _ in id }
  #expect(accepted.isEmpty)
  var restored = try FollowUps<String>(restoring: data, seen: []) { id, _ in id }
  #expect(restored.steering == nil)
  #expect(restored.next == nil)
  restored.paused = false
  #expect(restored.next?.id == id)
  restored.beginSubmission(id)
  #expect(restored.items.isEmpty)
  #expect(!restored.isEmpty)
  restored.finishSubmission(UUID(), accepted: true)
  #expect(!restored.isEmpty)
  restored.finishSubmission(id, accepted: false)
  #expect(restored.items.first?.id == id)
  #expect(restored.paused)
  restored.paused = false
  restored.beginSubmission(id)
  restored.finishSubmission(id, accepted: true)
  #expect(restored.isEmpty)
  #expect(try restored.archive { ($0, $0) } == nil)
}

@Test func temporaryFollowUpsNeverPersist() throws {
  var book = DraftBook<String>()
  book.togglePrivacy()
  book.text = "Private question"
  book.attach("temporary")
  var queue = FollowUps<String>()
  let draft = book.submit()
  let id = queue.append(try #require(draft))
  #expect(try queue.archive { ($0, $0) } == nil)
  queue.beginSubmission(id)
  #expect(try queue.archive { ($0, $0) } == nil)
}
