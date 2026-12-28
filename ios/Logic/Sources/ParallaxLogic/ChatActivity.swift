import Foundation

/// Only outstanding turn IDs and unread chat IDs survive a relaunch.
public struct ChatActivity: Codable, Equatable, Sendable {
  public private(set) var running: [String: UUID] = [:]
  public private(set) var unread: Set<String> = []

  public init() {}

  public mutating func start(_ turn: UUID, in thread: String) {
    running[thread] = turn
  }

  public mutating func finish(_ turn: UUID, in thread: String, completed: Bool, visible: Bool) {
    guard running[thread] == turn else { return }
    running[thread] = nil
    if completed && !visible { unread.insert(thread) }
  }

  public mutating func read(_ thread: String) {
    unread.remove(thread)
  }

  public mutating func remove(_ thread: String) {
    running[thread] = nil
    unread.remove(thread)
  }

  private static let key = "bok.chatActivity"

  public static func load(from defaults: UserDefaults = .standard) -> Self {
    guard let data = defaults.data(forKey: key),
      let activity = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
    return activity
  }

  public func save(to defaults: UserDefaults = .standard) {
    if running.isEmpty && unread.isEmpty { defaults.removeObject(forKey: Self.key) }
    else { defaults.set(try? JSONEncoder().encode(self), forKey: Self.key) }
  }
}
