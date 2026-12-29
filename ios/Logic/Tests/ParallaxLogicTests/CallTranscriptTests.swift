import Foundation
import ParallaxLogic
import Testing

@Suite struct CallTranscriptTests {
  private struct Turn: CallTurn {
    let id: UUID
    var answer = ""
    var interrupted = false
    var tools = 0
  }

  @Test func latestSnapshotWinsWithoutDuplicatingFragmentsOrRows() {
    var transcript = CallTranscript(thread: "origin")
    var rows = [Turn]()
    let first = UUID()
    transcript.delta(role: "user", text: "What is", in: &rows)
    transcript.delta(role: "user", text: " left?", in: &rows)
    #expect(transcript.partial == "What is left?")
    let inserted = transcript.receive(Turn(id: first), role: "user", in: &rows)
    #expect(inserted && transcript.partial.isEmpty)
    transcript.delta(role: "assistant", text: "One ", in: &rows)
    transcript.delta(role: "assistant", text: "item", in: &rows)
    transcript.receive(Turn(id: first, tools: 1), role: nil, in: &rows)
    #expect(rows.count == 1 && rows[0].answer == "One item")
    #expect(rows[0].tools == 1 && transcript.speaking)
    let receipt = Turn(id: first, answer: "One item.", tools: 1)
    transcript.receive(receipt, role: "assistant", in: &rows)
    transcript.delta(role: "assistant", text: "Tripod", in: &rows)
    #expect(rows[0].answer == "One item.\n\nTripod")
    let final = Turn(id: first, answer: "One item.\n\nTripod.", tools: 2)
    transcript.receive(final, role: "assistant", in: &rows)
    transcript.receive(final, role: nil, in: &rows)
    transcript.finish(in: &rows)
    #expect(rows.count == 1 && rows[0].answer == final.answer)
    #expect(!rows[0].interrupted && !transcript.speaking)
  }

  @Test func lateToolsAndStaleDeltasCannotStealTheCurrentTurn() {
    var transcript = CallTranscript(thread: "origin")
    let first = UUID(), second = UUID()
    var rows = [Turn]()
    transcript.receive(Turn(id: first), role: "user", in: &rows)
    transcript.delta(role: "assistant", text: "Earlier", in: &rows)
    transcript.receive(Turn(id: second), role: "user", in: &rows)
    #expect(rows[0].interrupted && rows[0].answer == "Earlier")
    transcript.delta(role: "assistant", text: "Latest", turnID: second, in: &rows)
    transcript.receive(
      Turn(id: first, answer: "Earlier", interrupted: true, tools: 1), role: nil, in: &rows)
    transcript.delta(role: "assistant", text: " ignored", turnID: first, in: &rows)
    transcript.finish(in: &rows)
    #expect(transcript.turn == second)
    #expect(rows.count == 2 && rows[0].tools == 1 && rows[0].interrupted)
    #expect(rows[1].answer == "Latest" && rows[1].interrupted)
  }

  @Test func typingMidSentencePreservesProvisionalSpeech() {
    var transcript = CallTranscript(thread: "origin")
    var rows = [Turn]()
    transcript.delta(role: "user", text: "Hold on", in: &rows)
    transcript.receive(Turn(id: UUID()), role: nil, in: &rows)
    #expect(transcript.partial == "Hold on")
    transcript.receive(Turn(id: UUID()), role: "user", in: &rows)
    #expect(transcript.partial.isEmpty)
    #expect(rows[0].interrupted && !rows[1].interrupted)
    transcript.finish(in: &rows)
    #expect(rows[1].interrupted)
  }

  @Test func receiptBelongsToItsOriginalDraftOnly() {
    var book = DraftBook<String>()
    book.text = "Same"
    book.leave(thread: "origin")
    book.text = "Same"
    book.acceptCallText("Same", inBackground: "origin")
    #expect(book.text == "Same")
    book.leave(thread: "other")
    book.resume(thread: "origin")
    #expect(book.current.isEmpty)
    book.text = "New version"
    book.acceptCallText("Older version")
    #expect(book.text == "New version")
    book.leave(thread: "origin")
    book.acceptCallText("Older version", inBackground: "origin")
    book.resume(thread: "origin")
    #expect(book.text == "New version")
    book.acceptCallText("New version")
    #expect(book.current.isEmpty)
    book.resume(thread: "other")
    #expect(book.text == "Same")
  }

  @Test func earlyHangupReturnsUnsentTextToTheNewChatStack() {
    var book = DraftBook<String>()
    book.text = "Older draft"
    book.leave(thread: nil)
    book.text = "Unsent note"
    book.leave(thread: "reserved")
    book.text = "Another chat"
    book.releaseUnsent(thread: "reserved")
    #expect(book.text == "Another chat")
    book.leave(thread: "other")
    book.resume(thread: "reserved")
    #expect(book.text.isEmpty)
    book.resume()
    #expect(book.text == "Unsent note")
    book.text = ""
    book.resume()
    #expect(book.text == "Older draft")
  }
}
