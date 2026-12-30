import ParallaxLogic
import Testing

private typealias Book = DraftBook<String>

@Test(arguments: ["", " \t\n", "\u{2003}\n", String(repeating: "a", count: 12001)])
func invalidSubmissionDoesNotEraseAnything(_ text: String) {
  var book = Book()
  book.text = text
  book.attach("letter")
  #expect(book.submit() == nil)
  #expect(book.text == text)
  #expect(book.current.attachment == "letter")
}

@Test(arguments: ["a", "🧑🏽‍🍳", "e\u{301}", "典", "🇮🇳"])
func wireLimitCountsUnicodeScalars(_ unit: String) {
  var book = Book()
  let body = String(repeating: unit, count: 12000 / unit.unicodeScalars.count)
  book.text = "  " + body + " \n"
  #expect(book.current.canSend)
  book.text = body + unit
  #expect(book.current.isTooLong)
  book.text = body
  #expect(book.submit()?.question == body)
}

@Test func temporaryDraftNeverReplacesParkedWork() {
  for send in [true, false] {
    var book = Book()
    book.text = "Original"
    book.attach("source")
    book.leave(thread: nil)
    book.togglePrivacy()
    book.text = "Private"
    book.attach("temporary attachment")
    if send { _ = book.submit() }
    book.leave(thread: nil)
    book.resume()
    #expect(!book.current.temporary)
    #expect(book.text == "Original")
    #expect(book.current.attachment == "source")
    book.leave(thread: "one")
    book.resume()
    #expect(book.current.isEmpty)
  }
}

@Test func replyRequiresPersistentContext() {
  var book = Book()
  book.togglePrivacy()
  book.attach("mail", forReply: true)
  #expect(book.current.isEmpty)
  book.togglePrivacy()
  book.attach("mail", forReply: true)
  book.togglePrivacy()
  #expect(!book.current.temporary)
  #expect(book.current.replyTo == "mail")
  book.attach(nil)
  #expect(book.current.replyTo == nil)
}

@Test func retryNeverOverwritesLaterTyping() throws {
  var book = Book()
  book.text = "first"
  let outgoing = book.submit()
  let sent = try #require(outgoing)
  book.text = "while waiting"
  book.recover(sent)
  #expect(book.text == "while waiting")
  book.leave(thread: "one")
  book.recover(sent, inBackground: "one")
  book.resume(thread: "one")
  #expect(book.text == "while waiting")
  book.text = ""
  book.recover(sent)
  #expect(book.text == "first")
}

@Test func unrelatedQuestionsSurviveNavigation() {
  var book = Book()
  book.text = "first question"
  book.leave(thread: nil)
  book.attach("email")
  book.text = "second question"
  book.leave(thread: nil)
  book.text = "reply to a different thread"
  book.leave(thread: "thread")
  book.resume()
  #expect(book.text == "second question")
  #expect(book.current.attachment == "email")
  book.attach(nil)
  book.text = ""
  book.resume()
  #expect(book.text == "first question")
  book.leave(thread: nil)
  book.resume(thread: "thread")
  #expect(book.text == "reply to a different thread")
}

@Test func answerChoicesStayWithUnsentAndFailedQuestions() throws {
  var book = Book()
  book.text = "Keep this"
  book.model = "example"
  book.effort = "high"
  book.leave(thread: "one")
  #expect(book.current.model == nil)
  book.resume(thread: "one")
  #expect(book.current.effort == "high")
  let submission = book.submit()
  let draft = try #require(submission)
  #expect(book.model == nil && book.effort == nil)
  book.recover(draft)
  #expect(book.current.model == "example")
  #expect(book.current.effort == "high")
  book.model = "another"
  #expect(book.effort == nil)
}

@Test func providerAndEffortStayTogether() throws {
  var book = DraftBook<String>()
  book.provider = "codex"
  book.text = "An original"
  book.model = "a"
  book.effort = "medium"
  book.leave(thread: "c")
  book.model = "another"
  book.effort = "high"
  book.provider = "studio"
  #expect(book.model == nil && book.effort == nil)
  book.provider = "auto"
  book.resume(thread: "c")
  #expect(book.provider == "codex" && book.effort == "medium" && book.model == "a")
  let submitted = book.submit()
  let old = try #require(submitted)
  book.provider = "studio"
  book.recover(old)
  #expect(book.provider == "codex" && book.effort == "medium")
}
