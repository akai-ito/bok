import Foundation

/// A test measures unaided retrieval. Lessons and self-comparisons never change this score.
public struct RecallScore: Codable, Equatable, Sendable {
  public static let goal = 3
  public private(set) var attempts = 0
  public private(set) var passed = 0
  public private(set) var progress = 0
  public private(set) var lastAttempt: Date?
  public var mastered: Bool { progress >= Self.goal }

  public func canCount(at now: Date, calendar: Calendar = .current) -> Bool {
    guard let lastAttempt else { return true }
    return lastAttempt < calendar.startOfDay(for: now)
  }

  fileprivate mutating func record(independent: Bool, at now: Date, calendar: Calendar) {
    guard canCount(at: now, calendar: calendar) else { return }
    attempts += 1
    lastAttempt = now
    if independent {
      passed += 1
      progress = min(progress + 1, Self.goal)
    }
  }

  fileprivate mutating func restart() { progress = 0 }
}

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
  private var history: RecallScore?
  public var score: RecallScore { history ?? RecallScore() }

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

  private func maskingAnswer(in text: String) -> String {
    let target = NSRegularExpression.escapedPattern(for: expression.phrase)
    return text.replacingOccurrences(
      of: #"(?<![\p{L}\p{N}])\#(target)(?![\p{L}\p{N}])"#, with: "____",
      options: [.regularExpression, .caseInsensitive])
  }

  public var testMeaning: String { maskingAnswer(in: expression.meaning) }

  public var testPrompt: String {
    let blank = maskingAnswer(in: expression.example)
    // Alternate a sentence with the underlying idea after a successful retrieval.
    if blank == expression.example || !score.passed.isMultiple(of: 2) {
      return maskingAnswer(in: thought)
    }
    return blank
  }

  /// Keep meaningful punctuation inside words, e.g. "we’ll" and "well".
  private static func normalized(_ text: String) -> String {
    text.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
      locale: Locale(identifier: "en_US_POSIX")
    )
    .replacingOccurrences(of: "’", with: "'")
    .replacingOccurrences(of: "‑", with: "-")
    .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  public func accepts(_ answer: String) -> Bool {
    let response = Self.normalized(answer)
    return !response.isEmpty && response == Self.normalized(expression.phrase)
  }

  public func alternative(for answer: String) -> Alternative? {
    expression.alternatives.first { Self.normalized($0.phrase) == Self.normalized(answer) }
  }

  fileprivate mutating func record(independent: Bool, at now: Date, calendar: Calendar) {
    var result = score
    result.record(independent: independent, at: now, calendar: calendar)
    history = result
  }

  fileprivate mutating func relearn() {
    guard score.mastered else { return }
    history?.restart()
    recalls = 0
    next = nil
  }

  fileprivate mutating func postpone(at now: Date, calendar: Calendar) {
    guard !score.mastered, (next ?? .distantPast) <= now else { return }
    next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
  }

  /// A repeat today can help recall, but it cannot earn credit for another day.
  public mutating func review(recalled: Bool, at now: Date, calendar: Calendar = .current) {
    if score.mastered || (next ?? .distantPast) > now { return }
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
    learning.filter { ($0.next ?? .distantPast) <= now }
  }

  public var learning: [ExpressionCard] { cards.filter { !$0.score.mastered } }

  public func test(allWords: Bool) -> [ExpressionCard] {
    // Include words that are between lessons. Put untouched words before today's repeats.
    (allWords ? cards : learning).shuffled().sorted {
      ($0.score.lastAttempt ?? .distantPast) < ($1.score.lastAttempt ?? .distantPast)
    }
  }

  public mutating func recordTest(
    _ card: ExpressionCard, independent: Bool, at now: Date, calendar: Calendar = .current
  ) {
    guard let index = cards.firstIndex(where: { $0.id == card.id }) else { return }
    cards[index].record(independent: independent, at: now, calendar: calendar)
  }

  public mutating func relearn(_ card: ExpressionCard) {
    guard let index = cards.firstIndex(where: { $0.id == card.id }) else { return }
    cards[index].relearn()
  }

  public mutating func review(_ card: ExpressionCard, recalled: Bool, at now: Date) {
    guard let i = cards.firstIndex(where: { $0.id == card.id }) else { return }
    cards[i].review(recalled: recalled, at: now)
  }

  public mutating func postpone(_ card: ExpressionCard, at now: Date, calendar: Calendar = .current)
  {
    guard let i = cards.firstIndex(where: { $0.id == card.id }) else { return }
    cards[i].postpone(at: now, calendar: calendar)
  }

  public mutating func keep(_ card: ExpressionCard) {
    guard !cards.contains(where: { $0.id == card.id }) else { return }
    cards.insert(card, at: 0)
  }

  public mutating func forget(_ card: ExpressionCard) {
    cards.removeAll { $0.id == card.id }
  }
}
