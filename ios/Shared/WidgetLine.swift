import Foundation
import Security

/// Only public text, attribution and a local expiry cross into the widget's access group.
/// The home cache includes the private reason and stays in the main app's container.
struct WidgetLine: Codable, Equatable, Sendable {
  static let kind = "DailyLine"
  let text, author: String
  let expires: Date

  private static var query: [String: Any]? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "BokQuoteGroup") as? String,
      !group.isEmpty else { return nil }
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrAccessGroup as String: group,
      kSecAttrService as String: "bok.daily.line",
      kSecAttrAccount as String: "today",
    ]
  }

  static func current(at date: Date) -> Self? {
    guard var q = query else { return nil }
    q[kSecReturnData as String] = true
    var data: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &data) == errSecSuccess,
      let bytes = data as? Data,
      let line = try? JSONDecoder().decode(Self.self, from: bytes),
      date < line.expires else { return nil }
    return line
  }

  func save() -> Bool {
    guard let q = Self.query, let bytes = try? JSONEncoder().encode(self) else { return false }
    let fields: [String: Any] = [
      kSecValueData as String: bytes,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let status = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
    if status == errSecSuccess { return true }
    guard status == errSecItemNotFound else { return false }
    return SecItemAdd(q.merging(fields) { _, new in new } as CFDictionary, nil) == errSecSuccess
  }

  static func clear() {
    if let query { SecItemDelete(query as CFDictionary) }
  }
}
