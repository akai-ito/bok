import Foundation
import ParallaxLogic
import Testing

@Test func taskSettingsPreserveSourcesAndOverrides() throws {
  let response = """
    {
      "codex_default":"hosted",
      "models": [{"id":"example","name":"Example","standard":"medium","efforts":["medium","high"]}],
      "tasks": [{
        "task":"chat","title":"Chat","description":"Answers questions.",
        "providers":["codex","studio"],"fields":["provider","reasoning","web_search"],
        "defaults":{"provider":"codex","timeout_seconds":1200,"max_attempts":1},
        "overrides":{"web_search":false,"reasoning":"high"},
        "effective":{"provider":"codex","model":"example","web_search":false,"reasoning":"high"},
        "sources":{"model":"Environment","reasoning":"Override"}
      }]
    }
    """
  let catalogue = try JSONDecoder().decode(ModelCatalogue.self, from: Data(response.utf8))
  let chat = try #require(catalogue.task("chat"))
  #expect(catalogue.codexModel(for: "chat") == "example")
  #expect(catalogue.codexModel(for: "draft") == "hosted")
  #expect(chat.overrides.customized)
  #expect(chat.overrides.webSearch == false)
  #expect(chat.overrides.shell == nil)
  #expect(chat.sources["model"] == "Environment")
  #expect(chat.defaults.timeoutSeconds == 1200)
  #expect(chat.defaults.maxAttempts == 1)
  #expect(catalogue.lookup(chat.effective.model)?.name == "Example")
  #expect(chat.reasoning(provider: "codex", model: nil, standard: "medium") == "high")
  #expect(chat.reasoning(provider: "studio", model: nil, standard: "medium") == "medium")
  #expect(chat.reasoning(provider: "codex", model: "other", standard: "off") == "off")
}

@Test func changingOneModelSettingLeavesOtherOverridesAlone() throws {
  func body(_ change: ModelChange) throws -> String {
    String(decoding: try JSONEncoder().encode(change), as: UTF8.self)
  }
  #expect(try body(.provider("studio")) == #"{"provider":"studio"}"#)
  #expect(try body(.model(nil)) == #"{"model":null}"#)
  #expect(try body(.reasoning("medium")) == #"{"reasoning":"medium"}"#)
  #expect(try body(.webSearch(false)) == #"{"web_search":false}"#)
  #expect(try body(.shell(nil)) == #"{"shell":null}"#)
  #expect(try body(.timeoutSeconds(75)) == #"{"timeout_seconds":75}"#)
  #expect(try body(.maxAttempts(2)) == #"{"max_attempts":2}"#)
}
