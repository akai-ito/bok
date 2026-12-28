import Foundation
import ParallaxLogic
import Testing

@Test func libraryAllowsOnlyWebLinks() {
  let text = LibraryMarkdown.inline(
    "Read [source](https://example.org/book) or [file](file:///private) or [app](custom://go) and [private](https://user@example.org).")
  #expect(String(text.characters) == "Read source or file or app and private.")
  #expect(text.runs.compactMap(\.link).map(\.absoluteString) == ["https://example.org/book"])
}

@Test func libraryPreviewKeepsLabelsAndWordBoundaries() {
  let value = "# **One**\n\n- [Two](https://example.org/two)\n- [Three](https://example.org/pa"
  #expect(LibraryMarkdown.preview(value) == "One Two Three")
  #expect(LibraryMarkdown.preview("“Words.”\n\n— Author\n\n[Book](https://example.org)") == "“Words.” — Author Book")
}


@Test func notebookPreviewShowsSearchHitOnFirstLine() {
  let body = String(repeating: "Background ", count: 12) + "[evidence](https://example.org)"
  let preview = LibraryMarkdown.preview(body, matching: "Evidence")
  #expect(preview.hasPrefix("…") && preview.hasSuffix("evidence") && preview.count < 40)
}
