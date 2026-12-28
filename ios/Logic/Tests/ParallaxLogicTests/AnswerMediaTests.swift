import Foundation
import ParallaxLogic
import Testing

@Test func inlinePhotoIsSeparateFromItsSource() throws {
  let markdown =
    "![At the pass](https://img.example.org/m.webp) [Photo credit](https://example.org/info) and [Film](https://example.org/f.mp4)"
  let line = AnswerMedia.split(try AttributedString(markdown: markdown))
  #expect(line.items.map(\.kind) == [.image, .video])
  #expect(line.items.first?.caption == "At the pass")
  #expect(line.text.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.org/info"])
  #expect(String(line.text.characters).contains("Photo credit"))
}

@Test func videoPageIsALink() throws {
  let line = AnswerMedia.split(try AttributedString(markdown: "[Tour](https://youtu.be/example)"))
  #expect(line.items.first?.kind == .watch)
}

@Test(arguments: [
  "http://images.example.org/m.jpg", "https://127.1/a", "https://[::1]/a",
  "https://box.local/img", "https://a.lan/img", "https://desk.example.ts.net/a",
  "https://a@bad.example/photo", "https://example.org:8080/img", "file:///x",
])
func untrustedDestinationsStayOutOfGallery(_ input: String) throws {
  let url = try #require(URL(string: input))
  #expect(!AnswerMedia.canEmbed(url))
}

@Test func privateMessageLinksNeverBecomeWebResources() throws {
  let line = AnswerMedia.split(try AttributedString(markdown: "[Group note](bok-item:example)"))
  let url = try #require(line.text.runs.compactMap(\.link).first)
  #expect(url.absoluteString == "bok-item:example")
  #expect(!AnswerMedia.webLink(url))
  #expect(line.items.isEmpty)
}

@Test func venuePhotoBelongsToOnePlaceAndOnePublisher() throws {
  let place = try #require(URL(string: "https://maps.apple.com/?q=Hill+House%2C+York"))
  let source = try #require(URL(string: "https://dining.example.org/bistro"))
  let direct = try #require(URL(string: "https://hillhouse.example.org/food/"))
  let links = [place, source]
  let preview = try #require(VenuePreview(links: links, allowLookup: true))
  #expect(VenuePreview(links: links, allowLookup: false) == nil)
  #expect(VenuePreview(links: [source], allowLookup: true) == nil)
  #expect(VenuePreview(links: [place], allowLookup: true) == nil)
  #expect(VenuePreview(links: links + [direct], allowLookup: true)?.page == direct)
  let tag = "<META content='../images/menu.jpg?a=1&amp;b=2' property=\"og:image\">"
  let title = "<meta property='og:title' content='Hill House dining'>"
  #expect(preview.image(in: Data(tag.utf8), from: source) == nil)
  #expect(preview.image(in: Data((tag + title).utf8), from: source)?.url.absoluteString
    == "https://dining.example.org/images/menu.jpg?a=1&b=2")
  #expect(preview.image(in: Data(("</head>" + tag).utf8), from: direct) == nil)
  for invalid in ["http://img.example.org/menu.jpg", "https://127.0.0.1/thing", "/logo.png", "data:text/plain,x"] {
    let html = "<meta name='twitter:image' content='" + invalid + "'>"
    #expect(preview.image(in: Data(html.utf8), from: direct) == nil)
  }
}

@Test func productionPreviewRequiresAnExplicitTitleAndPublisherMatch() throws {
  let place = try #require(URL(string: "https://maps.apple.com/?q=Playhouse%2C+York"))
  let venue = try #require(URL(string: "https://playhouse.example.org/"))
  let show = try #require(URL(string: "https://paperboats.example.org/tickets/"))
  let links = [place, venue, show]
  let preview = try #require(VenuePreview(links: links, allowLookup: true, workTitle: "Paper Boats"))
  #expect(preview.page == show)
  #expect(preview.name == "Paper Boats")
  #expect(VenuePreview(links: links, allowLookup: true, workTitle: "Boats")?.page == venue)
  #expect(VenuePreview(links: links, allowLookup: false, workTitle: "Paper Boats") == nil)
  let html = "<meta property='og:image' content='/poster.jpg'>"
  #expect(preview.image(in: Data(html.utf8), from: show)?.url.path == "/poster.jpg")
  #expect(preview.image(in: Data(html.utf8), from: venue) == nil)
}
