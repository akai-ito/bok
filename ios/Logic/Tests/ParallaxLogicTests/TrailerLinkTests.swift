import Testing
import ParallaxLogic

@Test func onlyVideoIDsGoToThePlayer() {
  let id = "Aa_b-230450"
  let expected = "https://www.youtube.com/watch?v=" + id
  for url in [expected, "https://youtu.be/" + id + "?si=tracking",
    "https://youtube.com/embed/" + id, expected + "&list=ignore"] {
    #expect(TrailerLink(url)?.url.absoluteString == expected)
  }
  for raw in ["https://youtube.com.example.org/watch?v=" + id, "https://youtube.com/shorts/" + id,
    "http://youtu.be/" + id, "https://youtu.be/bad%27string",
    expected + "&v=" + id, expected + "/more", "https://example.org/films"] {
    #expect(TrailerLink(raw) == nil)
  }
  #expect(TrailerLink(nil) == nil)
}
