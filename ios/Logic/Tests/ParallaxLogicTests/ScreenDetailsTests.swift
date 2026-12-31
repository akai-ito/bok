import Foundation
import ParallaxLogic
import Testing

@Test func programmeIsSeparateFromTicketDatesAndWorksWithoutImages() throws {
  let raw = """
    {"references":[],"origins":[],"images":[],"followUps":[],
     "festival":{"place":"Riverside","checked":"","gaps":[],
      "edition":{"year":2028,"start":"2028-06-01","end":"2028-06-05","venue":"Hall","visit":"",
        "url":"https://example.org/","tickets":"https://example.org/tickets"},
      "programme":{"year":2027,"label":"Concerts","url":"https://example.org/lineup",
        "picks":[{"title":"Nocturne","credit":"Orchestra","duration":"","screening":"",
        "url":"https://example.org/program","about":"Evening performance"}]}}}
    """
  let details = try JSONDecoder().decode(DiscoveryDetails.self, from: Data(raw.utf8))
  let festival = try #require(details.festival)
  #expect(details.hasReader && details.film == nil)
  #expect(festival.programme?.year == 2027)
  #expect(festival.programme?.picks.first?.photo == nil)
  let edition = try #require(festival.edition)
  #expect(edition.year == 2028 && edition.dates.contains("2028"))
  #expect(edition.ticketLink(on: .distantPast) != nil)
  #expect(edition.ticketLink(on: .distantFuture) == nil)
}

@Test func filmOrderKeepsTitlesSeparateFromWatchServices() throws {
  let raw = """
    {"references":[],"origins":[],"images":[],"followUps":[],
     "film":{"kind":"series","checked":"","gaps":[],"year":"2026","genre":"Mystery",
     "duration":"","certificate":"","credits":"","start":"","cast":[],"ratings":[],"related":[],
     "watch":[{"title":"Stream","offer":"Rental","url":"https://example.org/uk"}],
     "order":[{"title":"Season 1","year":"2026","duration":"6 episodes","url":"https://example.org/"}]}}
    """
  let details = try JSONDecoder().decode(DiscoveryDetails.self, from: Data(raw.utf8))
  let film = try #require(details.film)
  #expect(details.hasReader && details.festival == nil)
  #expect(film.order.first?.title == "Season 1" && film.watch.first?.offer == "Rental")
  #expect(film.trailer == nil)
}
