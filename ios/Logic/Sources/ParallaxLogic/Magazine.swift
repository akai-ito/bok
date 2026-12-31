import Foundation

/// Only opaque article IDs and scroll geometry go into the local bookmark.
/// New arrivals have no row until the reader requests them.
public struct Magazine: Codable, Equatable, Sendable {
  public private(set) var rows: [[String]] = []
  public private(set) var cover: String?
  public private(set) var anchor: String?
  public private(set) var inset: Double = 0
  public var order: [String] { rows.flatMap { $0 } }

  public init() {}

  public init(items: [String], opening: [[String]]) {
    var available = Set(items)
    for group in opening where !group.isEmpty && group.count <= 2 {
      guard group.allSatisfy(available.contains), Set(group).count == group.count else { continue }
      rows.append(group)
      available.subtract(group)
    }
    cover = rows.first?.first
    rows += items.filter { available.remove($0) != nil }.map { [$0] }
  }

  public func arrivals(_ items: [String]) -> [String] {
    let shown = Set(order)
    return items.filter { !shown.contains($0) }
  }

  public mutating func remember(_ id: String?, inset: Double = 0) {
    anchor = id
    self.inset = id == nil ? 0 : max(0, inset)
  }

  public mutating func reconcile(_ items: [String], opening: [[String]], links: [String: Set<String>]) {
    let live = Set(items)
    let previous = order
    rows = rows.flatMap { row -> [[String]] in
      let group = row.filter(live.contains)
      guard let first = group.first else { return [] }
      if group.count == 2 && links[first]?.contains(group[1]) != true {
        return group.map { [$0] }
      }
      return [group]
    }
    if rows.isEmpty {
      self = Self(items: items, opening: opening)
      return
    }
    if let anchor, !live.contains(anchor) {
      let next = previous.drop(while: { $0 != anchor }).first(where: live.contains)
      remember(next ?? rows.last?.first)
    }
    if let cover, !live.contains(cover) { self.cover = nil }
  }
}

/// Use the full composition when possible. Utility is a soft signal so a
/// diagram can still win. A book jacket or a poster never enters this contest.
public enum MagazinePhoto {
  public static func score(quality: Float, utility: Bool, aspect: Double, frame: Double) -> Double {
    let retention = min(aspect / frame, frame / aspect)
    return Double(quality) - (utility ? 0.28 : 0) - (1 - retention) * 0.8
  }
}
