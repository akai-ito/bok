import Foundation
import ParallaxLogic
import Testing

@Test func discoveryPreservesOriginsAndKeepsOnlyAttributablePhotos() throws {
  let raw = """
    {"origins":["m1","m2"],"references":[{"title":"Menu","url":"https://example.org/menu"}],
     "images":[
       {"title":"Courtyard","url":"https://images.example.org/c.jpg","source":"https://example.org/gallery"},
       {"title":"Duplicate","url":"https://images.example.org/c.jpg","source":"https://example.org/gallery"},
       {"title":"Unsafe","url":"http://localhost/c.jpg","source":"https://example.org/inner"},
       {"title":"No credit","url":"https://images.example.org/d.jpg","source":"file:///example"}],
     "followUps":[" Check times ", "", "Check times","What is on the menu?"]}
    """
  let value = try JSONDecoder().decode(DiscoveryDetails.self, from: Data(raw.utf8))
  #expect(value.origins == ["m1", "m2"])
  #expect(value.photos.map(\.caption) == ["Courtyard"])
  #expect(value.credits?.runs.compactMap(\.link).map(\.path) == ["/gallery"])
  #expect(value.references.map(\.title) == ["Menu"])
  #expect(value.prompts == ["Check times", "What is on the menu?"])
}


@Test func discoveryPreviewUsesCheckedPublisherAndMatchingTopic() throws {
  let source = try #require(URL(string: "https://press.example.org/books/river"))
  let card = try #require(VenuePreview(topic: "River Birds", publisher: source))
  let metadata = #"<meta property="og:title" content="River Birds"><meta property="og:image" content="/cover.jpg">"#
  #expect(card.image(in: Data(metadata.utf8), from: source)?.url.lastPathComponent == "cover.jpg")
  #expect(card.image(in: Data(metadata.replacingOccurrences(of: "River Birds", with: "Unrelated").utf8), from: source) == nil)
  #expect(VenuePreview(topic: "River Birds", publisher: source.appending(queryItems: [.init(name: "id", value: "1")])) == nil)
}
