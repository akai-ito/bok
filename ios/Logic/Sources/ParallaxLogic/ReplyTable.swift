import Foundation

/// A pipe row becomes a table only when the next line confirms its column layout.
public struct ReplyTable: Sendable {
  public let headings: [AttributedString]
  public private(set) var rows: [[AttributedString]] = []

  public init?(header: String, divider: String) {
    let names = Self.cells(header)
    let rules = Self.cells(divider)
    guard names.count >= 2, names.count == rules.count,
      rules.allSatisfy({ rule in
        var line = rule[...]
        if line.first == ":" { line = line.dropFirst() }
        if line.last == ":" { line = line.dropLast() }
        return !line.isEmpty && line.allSatisfy { $0 == "-" }
      })
    else { return nil }
    headings = names.map(Self.inline)
  }

  public mutating func append(_ source: String) -> Bool {
    let row = Self.cells(source)
    guard row.count == headings.count else { return false }
    rows.append(row.map(Self.inline))
    return true
  }

  private static func inline(_ cell: String) -> AttributedString {
    (try? AttributedString(markdown: cell, options: .init(interpretedSyntax: .inlineOnly)))
      ?? AttributedString(cell)
  }

  private static func cells(_ line: String) -> [String] {
    let text = line.trimmingCharacters(in: .whitespaces)
    var columns: [String] = []
    var cell = ""
    var escaped = false
    for ch in text {
      if escaped {
        if ch != "|" { cell.append("\\") }
        cell.append(ch)
        escaped = false
      } else if ch == "\\" {
        escaped = true
      } else if ch == "|" {
        columns.append(cell.trimmingCharacters(in: .whitespaces))
        cell = ""
      } else {
        cell.append(ch)
      }
    }
    if escaped { cell.append("\\") }
    if !cell.isEmpty { columns.append(cell.trimmingCharacters(in: .whitespaces)) }
    if text.first == "|" { columns.removeFirst() }
    return columns
  }
}
