import CryptoKit
import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
  private struct Preview: Decodable {
    let title, body: String
  }

  override func didReceive(_ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
    let info = request.content.userInfo
    guard let preview = info["bok_preview"] as? String,
      let data = Data(base64Encoded: preview), let key = AlertKey.read(),
      let box = try? AES.GCM.SealedBox(combined: data),
      let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key),
        authenticating: Data(((info["bok_thread"] as? String) ?? "updates").utf8)),
      let text = try? JSONDecoder().decode(Preview.self, from: plain),
      let content = request.content.mutableCopy() as? UNMutableNotificationContent
    else { contentHandler(request.content); return }
    content.title = text.title
    content.body = text.body
    contentHandler(content)
  }
}
