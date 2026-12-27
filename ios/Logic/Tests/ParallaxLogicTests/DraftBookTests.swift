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

@Test func discardRestoresTheWholeOriginal() {
  for temporary in [true, false] {
    var book = Book()
    book.text = "An unsent question"
    book.attach("agenda")
    if temporary { book.togglePrivacy() }
    book.suggest(id: "one", text: "First")
    #expect(book.current.attachment == nil)
    book.suggest(id: "two", text: "Second")
    book.togglePrivacy()
    book.text += " edited"
    book.attach("another")
    book.discardSuggestion()
    #expect(book.text == "An unsent question")
    #expect(book.current.attachment == "agenda")
    #expect(book.current.temporary == temporary)
    #expect(book.suggestionID == nil)
  }
}

@Test func noTemporaryContentSurvivesLeaving() {
  for send in [true, false] {
    for temporary in [true, false] {
      var book = Book()
      book.text = "Original"
      book.attach("source")
      if temporary { book.togglePrivacy() }
      book.suggest(id: "one", text: "First")
      book.togglePrivacy()
      if send { _ = book.submit() }
      book.leave(thread: nil)
      book.resume()
      book.discardSuggestion()
      #expect(!book.current.temporary)
      #expect(book.text == (temporary ? "" : "Original"))
      #expect(book.current.attachment == (temporary ? nil : "source"))
    }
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
  book.suggest(id: "s", text: "Something else")
  #expect(book.suggestionID == nil)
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
  book.suggest(id: "a", text: "suggestion")
  book.text += " revised"
  book.leave(thread: nil)
  book.text = "reply to a different thread"
  book.leave(thread: "thread")
  book.resume()
  #expect(book.text == "suggestion revised")
  book.discardSuggestion()
  #expect(book.current.attachment == "email")
  book.attach(nil)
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
