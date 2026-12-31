import Foundation
import ParallaxLogic
import Testing

@Test func discoveriesKeepOneReferenceToTheReaderPayload() {
  #expect(MemoryLayout<DiscoveryDetails>.size == MemoryLayout<UnsafeRawPointer>.size)
}

@Test func sessionKeepsVenueDayAndWallClock() throws {
  for kind in ["event", "activity", "workshop", "venue", "service", "essay"] {
    let data = """
      {"origins":[],"images":[],"references":[],"followUps":[],
        "\(kind)":{"label":"Studio","gaps":[],"checked":"2026-05-01","sections":{
        "sessions":[{"title":"Life drawing","detail":"Pencils provided","url":"https://example.org/",
          "date":"2027-01-03","time":"00:30"}]}}}
      """
    let details = try JSONDecoder().decode(DiscoveryDetails.self, from: Data(data.utf8))
    #expect(details.hasReader)
    let guide = try #require(details.guide)
    let entry = try #require(guide["sessions"].first)
    #expect(entry.sessionDate(locale: Locale(identifier: "en_GB")).contains("Sunday"))
    #expect(entry.sessionDate(short: true, locale: Locale(identifier: "en_GB")) == "3 Jan")
    #expect(entry.time == "00:30")
    #expect(guide["entry"].isEmpty)
    #expect(guide.place == nil)
  }
}
