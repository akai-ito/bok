import Foundation
import ParallaxLogic
import Testing

@Test func segmentSharesRequireComparableFigures() throws {
  let raw = """
    {"period":"2025","unit":"million","currency":"GBP","url":"https://example.org/",
     "revenue":120,"grossProfit":30,"segments":[
     {"title":"Hardware","revenue":100,"grossProfit":15},
     {"title":"Service","revenue":20,"grossProfit":15}]}
    """
  let results = try JSONDecoder().decode(CompanyDetails.Results.self, from: Data(raw.utf8))
  #expect(results.shares(profit: false).first == 100.0/120.0)
  #expect(results.shares(profit: true) == [0.5, 0.5])
  let partial = raw.replacingOccurrences(of: "30,", with: "50,")
  let missing = try JSONDecoder().decode(CompanyDetails.Results.self, from: Data(partial.utf8))
  #expect(missing.shares(profit: true).isEmpty)
  #expect(missing.amount(12500).hasSuffix("bn"))
}

@Test func articleConnectionsAndSpeechAreOptional() throws {
  let raw = """
    {"references":[],"origins":[],"images":[],"followUps":[],
     "relatedProfiles":[{"id":"maker","role":"maker","context":"Cedar","url":"https://example.org/"}],
     "technology":{"label":"Recorder","edition":"","checked":"","gaps":[],"examples":[],
      "samples":[{"url":"https://example.org/","title":"One","detail":"Narration","audio":"https://example.org/one.wav"},
                 {"url":"https://example.org/","title":"Two","detail":"Narration","audio":"https://127.0.0.1/two.wav"}],
      "steps":[],"options":[],"alternatives":[],"connections":[]}}
    """
  let data = try JSONDecoder().decode(DiscoveryDetails.self, from: Data(raw.utf8))
  #expect(data.hasReader)
  #expect(data.relatedProfiles?.first?.id == "maker")
  let tool = try #require(data.technology)
  #expect(tool.samples.compactMap(\.sample).count == 1)
}
