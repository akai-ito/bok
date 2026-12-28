import Contacts
import SwiftUI

/// Contact access is requested only when the user opens a card. A thumbnail lookup
/// never prompts, matches a name alone, or uses the last speaker as a group's identity.
private actor AddressBookPhotos {
  static let shared = AddressBookPhotos()
  private let contacts = CNContactStore()

  func thumbnail(phone: String?, email: String?, contactID: String?) -> Data? {
    let status = CNContactStore.authorizationStatus(for: .contacts)
    guard status == .authorized || status == .limited else { return nil }
    if let contactID {
      return try? contacts.unifiedContact(
        withIdentifier: contactID, keysToFetch: [CNContactThumbnailImageDataKey as CNKeyDescriptor]
      ).thumbnailImageData
    }
    let predicate: NSPredicate
    if let phone, !phone.isEmpty {
      predicate = CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phone))
    } else if let email, !email.isEmpty {
      predicate = CNContact.predicateForContacts(matchingEmailAddress: email)
    } else { return nil }
    guard let matches = try? contacts.unifiedContacts(
      matching: predicate, keysToFetch: [CNContactThumbnailImageDataKey as CNKeyDescriptor]),
      matches.count == 1 else { return nil }
    return matches[0].thumbnailImageData
  }
}

struct ContactAvatar: View {
  @Environment(Session.self) private var session
  let title: String
  let phone: String?
  var email: String?
  var chat: String?
  var contactID: String?
  var group = false
  var diameter: CGFloat = Measure.hit
  @State private var photo: UIImage?

  init(title: String, phone: String?, email: String? = nil, chat: String? = nil,
       group: Bool = false, diameter: CGFloat = Measure.hit, contactID: String? = nil) {
    self.title = title
    self.phone = phone
    self.email = email
    self.chat = chat
    self.group = group
    self.diameter = diameter
    self.contactID = contactID
  }

  init(item: Item, diameter: CGFloat) {
    let meta = item.meta
    self.init(
      title: item.kind == "mail" ? meta?.name ?? "" : item.title,
      phone: meta?.conversation_phone ?? meta?.fields?.first { $0.field == "phone" }?.value,
      email: item.kind == "mail" ? meta?.address : meta?.fields?.first { $0.field == "email" }?.value,
      chat: item.kind == "message" && meta?.self_chat != true ? meta?.chat : nil,
      group: meta?.group == true, diameter: diameter)
  }

  var body: some View {
    let tint = group ? Ink.Data.strength : Ink.Data.water
    ZStack {
      Circle().fill(tint.opacity(0.12))
      if let photo {
        Image(uiImage: photo).resizable().scaledToFill()
      } else if group {
        Image(systemName: "person.2.fill").glyph(diameter * 0.42)
      } else if let first = title.first, first.isLetter {
        Text(String(first).uppercased()).font(.system(size: diameter * 0.46, design: .serif))
      } else {
        Image(systemName: "person.fill").glyph(diameter * 0.4)
      }
    }
    .foregroundStyle(tint).frame(width: diameter, height: diameter).clipShape(Circle())
    .accessibilityHidden(true)
    .task(id: [phone, email, chat, contactID, session.connection?.address]) {
      photo = nil
      let connection = session.connection
      if !group, let data = await AddressBookPhotos.shared.thumbnail(
        phone: phone, email: email, contactID: contactID),
         let image = UIImage(data: data) {
        if !Task.isCancelled { photo = image }
        return
      }
      guard !Task.isCancelled, let chat, let connection else { return }
      let image = try? await connection.chatImage("conversations/" + chat + "/photo")
      if !Task.isCancelled, session.connection == connection { photo = image }
    }
  }
}

extension Connection {
  func chatImage(_ path: String) async throws -> UIImage {
    let (bytes, response) = try await Self.session.data(for: request(path))
    try check(response)
    guard let photo = UIImage(data: bytes) else { throw Failure("Couldn’t read the image.") }
    return photo
  }
}
