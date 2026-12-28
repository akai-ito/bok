import Foundation
import Testing
@testable import ParallaxLogic

@Test func independentChoicesAcrossChatsAndRelaunch() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let choices = ChatChoices(defaults: defaults)
  let first = ChatChoice(provider: "codex", model: "example", effort: "high")
  let other = ChatChoice(provider: "studio", effort: "medium")
  choices["a"] = first
  choices["b"] = other
  choices[nil] = other
  let relaunched = ChatChoices(defaults: defaults)
  var book = DraftBook<String>()
  book.text = "Remember the question"
  relaunched["b"]?.apply(to: &book)
  #expect(book.provider == "studio" && book.effort == "medium" && book.model == nil)
  relaunched["a"]?.apply(to: &book)
  #expect(book.text == "Remember the question")
  #expect(book.provider == "codex" && book.model == "example" && book.effort == "high")
  relaunched["a"] = ChatChoice(provider: "auto")
  #expect(relaunched[nil] == other)
  relaunched["a"] = nil
  #expect(relaunched["a"] == nil && relaunched["b"] == other)
  relaunched.clear()
  #expect(choices[nil] == nil && choices["b"] == nil)
}
