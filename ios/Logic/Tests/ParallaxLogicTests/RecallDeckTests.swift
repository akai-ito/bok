import Foundation
import ParallaxLogic
import Testing

private let card = ExpressionCard(
  thought: "Short and clear",
  expression: .init(
    phrase: "Concise", meaning: "To the point", challenge: "Describe a note",
    example: "The note was concise.", clue: "The essentials are still there.",
    alternatives: [.init("Abrupt", "Curt"), .init("Cryptic", "Mysterious")]))
private let now = Date(timeIntervalSinceReferenceDate: 600_000_000)

@Test func recallNeedsMoreThanOneDay() throws {
  var deck = RecallDeck(cards: [card])
  #expect(Set(card.choices.map(\.phrase)) == ["Concise", "Abrupt", "Cryptic"])
  deck.review(card, recalled: true, at: now)
  #expect(deck.ready(at: now).isEmpty)
  let second = try #require(deck.cards.first)
  #expect(second.expression.challenge == card.expression.challenge)
  #expect(second.expression.example == card.expression.example)
  deck.review(second, recalled: true, at: now)
  #expect(deck.cards[0].score.attempts == 0)
  let due = try #require(second.next)
  #expect(deck.ready(at: due) == [second])
  deck.review(second, recalled: true, at: due)
  #expect(deck.cards[0].recalls == 2)
  #expect(deck.cards[0].score.progress == 0)
  #expect(deck.ready(at: due.addingTimeInterval(86400)).isEmpty)
}

@Test func practiceAgainAndForget() throws {
  var deck = RecallDeck(cards: [card])
  deck.keep(card)
  deck.review(card, recalled: false, at: now)
  #expect(deck.cards.count == 1)
  #expect(deck.ready(at: now.addingTimeInterval(599)).isEmpty)
  #expect(deck.ready(at: now.addingTimeInterval(600)).count == 1)
  #expect(deck.cards[0].score.attempts == 0)
  let saved = try JSONEncoder().encode(deck)
  #expect(try JSONDecoder().decode(RecallDeck.self, from: saved) == deck)
  deck.forget(card)
  #expect(deck.cards.isEmpty)
}

private let phrase = ExpressionCard(
  thought: "The right word",
  expression: .init(
    phrase: "Le mot juste", meaning: "Just the right expression", challenge: "Describe a writer",
    example: "Le mot juste can be tricky. They found le mot juste.", clue: "Three words",
    alternatives: [.init("Déjà vu", "Familiar"), .init("Un bon mot", "A witty remark")]))

@Test func testAnswerToleratesDictationPunctuation() {
  #expect(card.testPrompt == "The note was ____.")
  #expect(phrase.testPrompt == "____ can be tricky. They found ____.")
  #expect(card.accepts("  “CONCISE!”  "))
  #expect(phrase.accepts("Le   MOT\njuste."))
  #expect(phrase.alternative(for: "Deja vu")?.meaning == "Familiar")
  #expect(!card.accepts("Inconcise"))
  #expect(!card.accepts("I think it's concise."))
  #expect(!card.accepts("..."))
  #expect(!phrase.accepts("Le mot"))
}

private let calendar: Calendar = {
  var c = Calendar(identifier: .gregorian)
  c.timeZone = TimeZone(secondsFromGMT: 0)!
  return c
}()

private func day(_ distance: Int) -> Date {
  now.addingTimeInterval(86_400 * Double(distance))
}

@Test func hintOrMissLocksOnlyTodaysCredit() {
  var deck = RecallDeck(cards: [card])
  deck.recordTest(card, independent: false, at: now, calendar: calendar)
  deck.recordTest(card, independent: true, at: now.addingTimeInterval(3600), calendar: calendar)
  #expect(deck.cards[0].score.progress == 0)
  #expect(deck.cards[0].score.attempts == 1)
  deck.recordTest(card, independent: true, at: day(1), calendar: calendar)
  deck.recordTest(card, independent: true, at: day(1), calendar: calendar)
  deck.recordTest(card, independent: false, at: day(2), calendar: calendar)
  let score = deck.cards[0].score
  #expect(score.progress == 1)
  #expect(score.passed == 1)
  #expect(score.attempts == 3)
  #expect(!score.canCount(at: now, calendar: calendar))
  #expect(score.canCount(at: day(3), calendar: calendar))
}

@Test func testWhileWaitingForALesson() throws {
  var deck = RecallDeck(cards: [card, phrase])
  deck.review(card, recalled: true, at: now)
  deck.recordTest(card, independent: true, at: now, calendar: calendar)
  #expect(deck.ready(at: now) == [phrase])
  let round = deck.test(allWords: false)
  #expect(round.map(\.id) == [phrase.id, card.id])
  #expect(deck.test(allWords: true).count == 2)
  let data = try JSONEncoder().encode(deck)
  let reopened = try JSONDecoder().decode(RecallDeck.self, from: data)
  #expect(reopened == deck)
  #expect(reopened.cards[0].score.progress == 1)
}

@Test func masteredWordsLeavePracticeUntilExplicitlyReturned() throws {
  var deck = RecallDeck(cards: [card, phrase])
  for i in 0..<RecallScore.goal {
    deck.recordTest(card, independent: true, at: day(i), calendar: calendar)
  }
  #expect(deck.ready(at: day(365)) == [phrase])
  #expect(deck.test(allWords: false) == [phrase])
  #expect(Set(deck.test(allWords: true).map(\.id)) == [card.id, phrase.id])
  deck.recordTest(card, independent: false, at: day(365), calendar: calendar)
  #expect(deck.cards[0].score.mastered)
  deck.recordTest(card, independent: true, at: day(366), calendar: calendar)
  #expect(deck.cards[0].score.progress == RecallScore.goal)
  let data = try JSONEncoder().encode(deck)
  var reopened = try JSONDecoder().decode(RecallDeck.self, from: data)
  #expect(reopened.cards[0].score.mastered)
  reopened.relearn(card)
  #expect(reopened.ready(at: day(366)).count == 2)
  #expect(reopened.cards[0].score.progress == 0)
  #expect(reopened.cards[0].score.passed == RecallScore.goal + 1)
  reopened.recordTest(card, independent: true, at: day(366), calendar: calendar)
  #expect(reopened.cards[0].score.progress == 0)
  reopened.recordTest(card, independent: true, at: day(367), calendar: calendar)
  #expect(reopened.cards[0].score.progress == 1)
  reopened.forget(card)
  #expect(reopened.test(allWords: true) == [phrase])
}

@Test func noScoreOnForgottenWord() {
  var deck = RecallDeck(cards: [])
  deck.recordTest(card, independent: true, at: now)
  #expect(deck.cards.isEmpty)
  #expect(deck.test(allWords: true).isEmpty)
  #expect(deck.test(allWords: false).isEmpty)
}

@Test func selfComparisonCanDeferButNeverEarnsCredit() {
  var deck = RecallDeck(cards: [card])
  deck.postpone(card, at: now, calendar: calendar)
  #expect(deck.ready(at: now).isEmpty)
  #expect(deck.ready(at: day(1)).count == 1)
  #expect(deck.cards[0].recalls == 0)
  #expect(deck.cards[0].score.progress == 0)
  #expect(deck.cards[0].score.attempts == 0)
  #expect(deck.test(allWords: false).count == 1)
}

@Test func testsMaskWholeWordsAndVaryTheCue() {
  let art = ExpressionCard(
    thought: "Creative work",
    expression: .init(
      phrase: "Art", meaning: "Art is an expression of imagination.",
      challenge: "Describe a drawing",
      example: "They started making art.", clue: "Think of a gallery.",
      alternatives: [.init("Skill", "Ability"), .init("Verse", "Poetry")]))
  #expect(art.testPrompt == "They started making ____.")
  #expect(art.testMeaning == "____ is an expression of imagination.")
  var deck = RecallDeck(cards: [art])
  deck.recordTest(art, independent: true, at: now, calendar: calendar)
  #expect(deck.cards[0].testPrompt == art.thought)
  deck.recordTest(art, independent: true, at: day(1), calendar: calendar)
  #expect(deck.cards[0].testPrompt == art.testPrompt)
}
