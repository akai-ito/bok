import Foundation

/// Related reading only. A title appearing in prose never links an identity.
public enum NotebookMentions {
  public static func references(_ pages: [String: String], in body: String,
                                explicit: Set<String>) -> Set<String> {
    let byTitle = Dictionary(grouping: pages.keys) { ContactMatch.name(pages[$0] ?? "") }
    var matches = explicit.intersection(pages.keys)
    for ids in byTitle.values {
      guard ids.count == 1, let id = ids.first, !matches.contains(id),
        let title = pages[id], title.contains(where: \.isLetter),
        title.filter({ $0.isLetter || $0.isNumber }).count >= 3 else { continue }
      var start = body.startIndex
      while let hit = body.range(of: title, options: [.diacriticInsensitive],
                                 range: start..<body.endIndex) {
        let previous = hit.lowerBound == body.startIndex ? nil : body[body.index(before: hit.lowerBound)]
        let next = hit.upperBound == body.endIndex ? nil : body[hit.upperBound]
        func joined(_ character: Character?) -> Bool {
          guard let character else { return false }
          return character.isLetter || character.isNumber || "_/@".contains(character)
        }
        if !joined(previous), !joined(next) {
          matches.insert(id)
          break
        }
        start = hit.upperBound
      }
    }
    return matches
  }
}
