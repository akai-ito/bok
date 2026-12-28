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
  #expect(second.challenge != card.challenge)
  deck.review(second, recalled: true, at: now)
  #expect(deck.remembered == 0)
  let due = try #require(second.next)
  #expect(deck.ready(at: due) == [second])
  deck.review(second, recalled: true, at: due)
  #expect(deck.remembered == 1)
  #expect(deck.ready(at: due.addingTimeInterval(86400)).isEmpty)
}

@Test func practiceAgainAndForget() throws {
  var deck = RecallDeck(cards: [card])
  deck.keep(card)
  deck.review(card, recalled: false, at: now)
  #expect(deck.cards.count == 1)
  #expect(deck.ready(at: now.addingTimeInterval(599)).isEmpty)
  #expect(deck.ready(at: now.addingTimeInterval(600)).count == 1)
  #expect(deck.remembered == 0)
  let saved = try JSONEncoder().encode(deck)
  #expect(try JSONDecoder().decode(RecallDeck.self, from: saved) == deck)
  deck.forget(card)
  #expect(deck.cards.isEmpty)
}
