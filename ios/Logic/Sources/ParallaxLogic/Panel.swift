import Foundation

/// Reject invalid data at the boundary, before a view can index an empty collection.
/// Limits mirror the server contract. A chart always has at least one finite reading.
public struct Panel: Decodable, Sendable {
  public enum Kind: String, Decodable, Sendable { case chart, list }
  public struct Point: Decodable, Sendable {
    public let label: String
    public let quantity, group: String?
    public let value: Double?
  }
  public let kind: Kind
  public let title, unit: String
  public let items: [Point]
  private enum Key: CodingKey { case kind, title, unit, items }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Key.self)
    kind = try c.decode(Kind.self, forKey: .kind)
    title = try c.decode(String.self, forKey: .title)
    unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? ""
    items = try c.decode([Point].self, forKey: .items)
    guard (1...30).contains(items.count), (1...120).contains(title.unicodeScalars.count),
      unit.unicodeScalars.count <= 24
    else {
      throw DecodingError.dataCorruptedError(
        forKey: .items, in: c, debugDescription: "Invalid panel bounds")
    }
    for item in items {
      guard (1...180).contains(item.label.unicodeScalars.count),
        (item.quantity?.unicodeScalars.count ?? 0) <= 80,
        (item.group?.unicodeScalars.count ?? 0) <= 80,
        kind != .chart || item.value != nil,
        item.value.map({ $0.isFinite && abs($0) <= 1e12 }) ?? true
      else {
        throw DecodingError.dataCorruptedError(
          forKey: .items, in: c, debugDescription: "Invalid panel item")
      }
    }
  }

  public func selectedIndex(_ index: Int?) -> Int {
    min(max(index ?? (items.count - 1), 0), items.count - 1)
  }

  public var axisLabels: [Int] {
    let last = items.count - 1
    if last <= 3 { return Array(items.indices) }
    return (0...3).map { Int((Double(last * $0) / 3).rounded()) }
  }
}
