import Foundation
import ParallaxLogic
import Testing

@Test func magazineKeepsItsPlaceAcrossArrivalsAndInterruptions() throws {
  let ids = ["a", "b", "c", "d", "e", "f"]
  let opening = [["c"], ["a", "d"], ["e"], ["a"], ["missing"]]
  var issue = Magazine(items: ids, opening: opening)
  #expect(issue.order == ["c", "a", "d", "e", "b", "f"])
  issue.remember("a", inset: 92)
  let data = try JSONEncoder().encode(issue)
  var restored = try JSONDecoder().decode(Magazine.self, from: data)
  let incoming = ["g", "h"] + ids
  restored.reconcile(incoming, opening: [["g"]], links: ["a": ["d"]])
  #expect(restored == issue)
  #expect(restored.arrivals(incoming) == ["g", "h"])
  restored.reconcile(["g","h","b","d","e","f"], opening: [], links: [:])
  #expect(restored.order == ["d","e","b","f"])
  #expect(restored.cover == nil)
  #expect(restored.anchor == "d")
  #expect(restored.inset == 0)
  restored.reconcile(["g","h"], opening: [["h"]], links: [:])
  #expect(restored.order == ["h","g"])
}

@Test func magazineDissolvesStaleConnectionsAndNeverPairsByAccident() {
  var issue = Magazine(items: ["a","b","c"], opening: [["a"],["b","c"]])
  issue.reconcile(["a","b","c"], opening: [], links: [:])
  #expect(issue.rows == [["a"], ["b"], ["c"]])
  #expect(Magazine(items: ["a","b","c"], opening: [["a","a"],["b","z"]]).rows == issue.rows)
}

@Test func compositionMattersWhenChoosingACover() {
  let wide = MagazinePhoto.score(quality: 0.7, utility: false, aspect: 2.4, frame: 0.8)
  let tall = MagazinePhoto.score(quality: 0.5, utility: false, aspect: 0.78, frame: 0.8)
  let scan = MagazinePhoto.score(quality: 0.6, utility: true, aspect: 0.8, frame: 0.8)
  #expect(tall > wide && tall > scan)
}
