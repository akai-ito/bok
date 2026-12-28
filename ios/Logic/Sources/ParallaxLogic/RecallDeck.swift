import Foundation

public struct ExpressionCard: Codable, Identifiable, Equatable, Sendable {
  public struct Alternative: Codable, Equatable, Sendable {
    public let phrase, meaning: String
    public init(_ phrase: String, _ meaning: String) {
      self.phrase = phrase
      self.meaning = meaning
    }
  }

  public let thought: String
  public let expression: Expression
  public var id: String { expression.phrase.lowercased() }
  public private(set) var next: Date?
  public private(set) var recalls = 0

  public struct Expression: Codable, Equatable, Sendable {
    public let phrase, meaning, challenge, example, clue: String
    public let alternatives: [Alternative]

    public init(
      phrase: String, meaning: String, challenge: String, example: String, clue: String,
      alternatives: [Alternative]
    ) {
      self.phrase = phrase
      self.meaning = meaning
      self.challenge = challenge
      self.example = example
      self.clue = clue
      self.alternatives = alternatives
    }
  }

  public init(thought: String, expression: Expression) {
    self.thought = thought
    self.expression = expression
  }

  public var choices: [Alternative] {
    expression.alternatives + [Alternative(expression.phrase, expression.meaning)]
  }
  public var challenge: String {
    switch recalls {
    case 0: expression.challenge
    case 1: "Use the expression in a message about a plan that changed."
    default: "Use it in one sentence about something you did this week."
    }
  }

  /// A repeat today can help recall, but it cannot earn credit for another day.
  public mutating func review(recalled: Bool, at now: Date, calendar: Calendar = .current) {
    if let next, next > now { return }
    recalls = recalled ? min(recalls + 1, 3) : 0
    let days = [0, 1, 3, 7][recalls]
    next =
      recalled
      ? calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now))
      : now.addingTimeInterval(600)
  }
}

public struct RecallDeck: Codable, Equatable, Sendable {
  public private(set) var cards: [ExpressionCard]
  public init(cards: [ExpressionCard]) { self.cards = cards }

  public func ready(at now: Date) -> [ExpressionCard] {
    cards.filter { ($0.next ?? .distantPast) <= now }
  }

  public var remembered: Int { cards.count { $0.recalls >= 2 } }

  public mutating func review(_ card: ExpressionCard, recalled: Bool, at now: Date) {
    guard let i = cards.firstIndex(of: card) else { return }
    cards[i].review(recalled: recalled, at: now)
  }

  public mutating func keep(_ card: ExpressionCard) {
    guard !cards.contains(where: { $0.id == card.id }) else { return }
    cards.insert(card, at: 0)
  }

  public mutating func forget(_ card: ExpressionCard) {
    cards.removeAll { $0.id == card.id }
  }
}
