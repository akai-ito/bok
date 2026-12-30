import CryptoKit
import Foundation
import Security

/// Only Bok and its notification service share this device's preview key.
enum AlertKey {
  private static var query: [String: Any]? {
    guard let group = Bundle.main.object(forInfoDictionaryKey: "BokAlertGroup") as? String,
      !group.isEmpty else { return nil }
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrAccessGroup as String: group,
      kSecAttrService as String: "bok.alert.preview",
      kSecAttrAccount as String: "device",
    ]
  }

  static func read(create: Bool = false) -> Data? {
    guard let query else { return nil }
    var lookup = query
    lookup[kSecReturnData as String] = true
    var value: CFTypeRef?
    let status = SecItemCopyMatching(lookup as CFDictionary, &value)
    if status == errSecSuccess { return value as? Data }
    guard create, status == errSecItemNotFound else { return nil }
    var record = query
    let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    record[kSecValueData as String] = key
    record[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    guard SecItemAdd(record as CFDictionary, nil) == errSecSuccess else { return nil }
    return key
  }

  static func clear() {
    if let query { SecItemDelete(query as CFDictionary) }
  }
}
