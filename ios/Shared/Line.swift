import Foundation

enum Daily {
  struct Passage {
    let opening, closing, author, book: String
    init(_ opening: String, _ closing: String, _ author: String, _ book: String) {
      self.opening = opening
      self.closing = closing
      self.author = author
      self.book = book
    }
    var line: String { "“" + opening + " " + closing + "”" }
  }
  static let passages = [
    Passage(
      "We are such stuff", "as dreams are made on", "William Shakespeare", "The Tempest · Act IV"),
    Passage("I am a part of all", "that I have met", "Alfred, Lord Tennyson", "Ulysses"),
    Passage("We live, as we dream", "— alone.", "Joseph Conrad", "Heart of Darkness · Part I"),
    Passage("The child is father", "of the man", "William Wordsworth", "My Heart Leaps Up"),
    Passage(
      "It’s a poor sort of memory", "that only works backwards.", "Lewis Carroll",
      "Through the Looking-Glass · Chapter V"),
    Passage(
      "The world is full", "of obvious things", "Arthur Conan Doyle",
      "The Hound of the Baskervilles"),
    Passage(
      "There is no frigate", "like a book", "Emily Dickinson", "There is no Frigate like a Book"),
  ]
  static func passage(_ date: Date) -> Passage {
    let ordinal = Calendar(identifier: .gregorian).ordinality(of: .day, in: .year, for: date) ?? 1
    return passages[ordinal % passages.count]
  }
  static func line(_ date: Date) -> String { passage(date).line }
}
