import Foundation

public enum ContactMatch {
  /// Each set comes from one address-book lookup for one phone number or email.
  /// A shared number can be disambiguated by a second field. Conflicts need review.
  public static func candidates(_ results: [Set<String>]) -> Set<String> {
    let matches = results.filter { !$0.isEmpty }
    guard let first = matches.first else { return [] }
    let common = matches.dropFirst().reduce(first) { $0.intersection($1) }
    return common.isEmpty ? matches.reduce([]) { $0.union($1) } : common
  }

  public static func name(_ value: String) -> String {
    value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
