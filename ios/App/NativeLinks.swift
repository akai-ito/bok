import ContactsUI
import EventKitUI
import MessageUI
import SwiftUI
import UserNotifications

// Keep the store alive for the lifetime of the event, including while editing.
private struct CalendarOccurrence: Identifiable {
  let id = UUID()
  let store: EKEventStore
  let event: EKEvent
}

private struct EventViewer: UIViewControllerRepresentable {
  let occurrence: CalendarOccurrence
  @Environment(\.dismiss) private var dismiss
  func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }
  func makeUIViewController(context: Context) -> UINavigationController {
    let view = EKEventViewController()
    view.event = occurrence.event
    view.allowsEditing = true
    view.delegate = context.coordinator
    return UINavigationController(rootViewController: view)
  }
  func updateUIViewController(_ vc: UINavigationController, context: Context) {}

  final class Coordinator: NSObject, EKEventViewDelegate {
    let dismiss: DismissAction
    init(dismiss: DismissAction) { self.dismiss = dismiss }
    func eventViewController(
      _ controller: EKEventViewController, didCompleteWith action: EKEventViewAction
    ) {
      Task { @MainActor [dismiss] in dismiss() }
    }
  }
}

@MainActor struct CalendarLink<Content: View>: View {
  let item: Item
  @ViewBuilder var content: () -> Content
  @State private var chosen: CalendarOccurrence?
  @State private var problem = ""
  @State private var opening = false
  var body: some View {
    Button {
      Task { await open() }
    } label: {
      content()
    }.buttonStyle(.plain)
      .disabled(opening)
      .sheet(item: $chosen) { occurrence in
        EventViewer(occurrence: occurrence).ignoresSafeArea()
      }
      .alert(
        "Calendar",
        isPresented: Binding(get: { !problem.isEmpty }, set: { if !$0 { problem = "" } })
      ) {
        Button("OK") { problem = "" }
      } message: {
        Text(problem)
      }
  }
  func open() async {
    guard !opening else { return }
    opening = true
    defer { opening = false }
    do {
      guard let uid = item.meta?.uid else { throw Failure("This item has no Calendar identifier.") }
      let store = EKEventStore()
      guard try await store.requestFullAccessToEvents() else {
        throw Failure("Enable calendar access to view this event.")
      }
      let allDay = item.date.count == 10
      let fractional = ISO8601DateFormatter()
      fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      let f = DateFormatter()
      f.locale = Locale(identifier: "en_US_POSIX")
      f.dateFormat = "yyyy-MM-dd"
      guard
        let start = allDay
          ? f.date(from: item.date)
          : ISO8601DateFormatter().date(from: item.date) ?? fractional.date(from: item.date)
      else { throw Failure("The event date couldn’t be read.") }
      let predicate = store.predicateForEvents(
        withStart: start.addingTimeInterval(-86400), end: start.addingTimeInterval(86400),
        calendars: nil)
      let matches = store.events(matching: predicate).filter { event in
        guard event.calendarItemExternalIdentifier == uid, let date = event.startDate else {
          return false
        }
        return allDay ? date.dayID == item.date : abs(date.timeIntervalSince(start)) < 1
      }
      guard matches.count == 1 else {
        throw Failure(
          matches.isEmpty
            ? "This occurrence isn’t in the calendars synced to your iPhone."
            : "More than one calendar contains this occurrence.")
      }
      chosen = CalendarOccurrence(store: store, event: matches[0])
    } catch { problem = error.localizedDescription }
  }
}

struct ContactViewer: UIViewControllerRepresentable {
  let contact: CNContact
  func makeUIViewController(context: Context) -> CNContactViewController {
    let c = CNContactViewController(for: contact)
    c.allowsEditing = true
    return c
  }
  func updateUIViewController(_ vc: CNContactViewController, context: Context) {}
}

/// Suggest a name on a people page only when Contacts access is already granted.
/// The user chooses whether to inspect the card. This never saves an identity link.
struct NotebookContact: View {
  let name: String
  @State private var candidate: CNContact?

  var body: some View {
    Group {
      if let candidate {
        NavigationLink {
          ContactViewer(contact: candidate)
            .navigationTitle("Contact").navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .navigationBarBackButtonHidden()
        } label: {
          let title = CNContactFormatter.string(from: candidate, style: .fullName) ?? name
          HStack(spacing: Measure.inset) {
            ContactAvatar(title: title, phone: candidate.phoneNumbers.first?.value.stringValue,
                          email: candidate.emailAddresses.first?.value as String?)
            VStack(alignment: .leading, spacing: Measure.tight) {
              Text("Possible contact").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
              Text(verbatim: title).font(TypeStyle.cardTitle).foregroundStyle(Ink.primary)
            }
            Spacer()
            Image(systemName: "chevron.right").glyph(12).foregroundStyle(Ink.secondary)
          }.padding(Measure.inset).background(Ink.surface, in: .rect(cornerRadius: Measure.cardRadius))
        }.buttonStyle(.plain).accessibilityIdentifier("Possible contact")
      } else {
        PersonLink(label: name, address: nil, confirmName: true, buttonTitle: "Find in Contacts")
          .buttonStyle(.glass).tint(Ink.Data.water)
      }
    }
    .task(id: name) {
      candidate = nil
      let access = CNContactStore.authorizationStatus(for: .contacts)
      guard (access == .authorized || access == .limited), name.count >= 2,
        let cards = try? CNContactStore().unifiedContacts(
          matching: CNContact.predicateForContacts(matchingName: name),
          keysToFetch: [CNContactViewController.descriptorForRequiredKeys(),
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactGivenNameKey as CNKeyDescriptor, CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor]),
        cards.count == 1, let card = cards.first,
        [card.givenName, CNContactFormatter.string(from: card, style: .fullName) ?? ""]
          .contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame })
      else { return }
      candidate = card
    }
  }
}

struct PersonLink: View {
  let label: String
  let address: String?
  var phone: String? = nil
  var confirmName = false
  var buttonTitle: String?
  @State private var contacts: [CNContact] = []
  @State private var showing = false
  @State private var errorText = ""
  private var nameOnly: Bool { confirmName && phone == nil }
  private var exactMatch: CNContact? {
    guard !nameOnly, contacts.count == 1, let contact = contacts.first else { return nil }
    if let phone, !contact.phoneNumbers.contains(where: {
      $0.value.stringValue.filter(\.isNumber) == phone.filter(\.isNumber)
    }) { return nil }
    if let address, !address.isEmpty, !contact.emailAddresses.contains(where: {
      ($0.value as String).caseInsensitiveCompare(address) == .orderedSame
    }) { return nil }
    return contact
  }
  var body: some View {
    Button {
      Task { await show() }
    } label: {
      Label(buttonTitle ?? label, systemImage: "person.crop.circle").lineLimit(1)
        .frame(minHeight: Measure.hit)
    }
    .accessibilityHint(nameOnly ? "Find possible contacts by name" : "View contact")
    .sheet(isPresented: $showing) {
      NavigationStack {
        Group {
          if let exactMatch {
            ContactViewer(contact: exactMatch)
          } else {
            List(contacts, id: \.identifier) { contact in
              NavigationLink {
                ContactViewer(contact: contact)
              } label: {
                VStack(alignment: .leading) {
                  Text(CNContactFormatter.string(from: contact, style: .fullName) ?? label)
                  if let value = contact.phoneNumbers.first?.value.stringValue {
                    Text(value).font(TypeStyle.caption).foregroundStyle(.secondary)
                  }
                  if let value = contact.emailAddresses.first?.value {
                    Text(value as String).font(TypeStyle.caption).foregroundStyle(.secondary)
                  }
                }
              }
            }.navigationTitle(nameOnly ? "Possible contacts" : "Choose a contact")
          }
        }.toolbar {
          ToolbarItem(placement: .confirmationAction) { Button("Done") { showing = false } }
        }
      }
    }
    .alert(
      "Contacts",
      isPresented: Binding(get: { !errorText.isEmpty }, set: { if !$0 { errorText = "" } })
    ) {
      Button("OK") { errorText = "" }
    } message: {
      Text(errorText)
    }
  }
  func show() async {
    do {
      let store = CNContactStore()
      guard try await store.requestAccess(for: .contacts) else {
        throw Failure("Allow access to the contact you want to open.")
      }
      let predicate: NSPredicate
      if let phone {
        predicate = CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phone))
      } else if let address, !address.isEmpty {
        predicate = CNContact.predicateForContacts(matchingEmailAddress: address)
      } else {
        predicate = CNContact.predicateForContacts(matchingName: label)
      }
      contacts = try store.unifiedContacts(
        matching: predicate,
        keysToFetch: [
          CNContactViewController.descriptorForRequiredKeys(),
          CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
          CNContactEmailAddressesKey as CNKeyDescriptor,
          CNContactPhoneNumbersKey as CNKeyDescriptor,
        ])
      if contacts.isEmpty {
        errorText = "No matching contact is available on this device."
      } else {
        showing = true
      }
    } catch { errorText = error.localizedDescription }
  }
}

struct ComposeMail: UIViewControllerRepresentable {
  let recipient: String
  let subject: String
  let bodyText: String
  let completion: (MFMailComposeResult) -> Void
  @MainActor class Coordinator: NSObject, @preconcurrency MFMailComposeViewControllerDelegate {
    let parent: ComposeMail
    init(_ parent: ComposeMail) { self.parent = parent }
    func mailComposeController(
      _ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult,
      error: Error?
    ) {
      parent.completion(result)
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeUIViewController(context: Context) -> MFMailComposeViewController {
    let vc = MFMailComposeViewController()
    vc.setToRecipients([recipient])
    vc.setSubject(subject)
    vc.setMessageBody(bodyText, isHTML: false)
    vc.mailComposeDelegate = context.coordinator
    return vc
  }
  func updateUIViewController(_ vc: MFMailComposeViewController, context: Context) {}
}

/// Mail identity comes from the envelope. A name mentioned in prose may be anyone.
struct MailPeople: View {
  let item: Item

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      if let address = item.meta?.address, !address.isEmpty {
        MailCorrespondent(address: address, name: item.meta?.name)
      } else if let sender = item.meta?.sender, !sender.isEmpty {
        SelectablePassage(AttributedString(sender), style: .subheadline)
      }
      recipients("To", item.meta?.to ?? [])
      recipients("Cc", item.meta?.cc ?? [])
    }.font(TypeStyle.detail)
  }

  @ViewBuilder private func recipients(_ role: String, _ addresses: [String]) -> some View {
    if let first = addresses.first {
      DisclosureGroup {
        ForEach(Array(Set(addresses)).sorted(), id: \.self) { address in
          MailCorrespondent(address: address, name: nil)
        }
      } label: {
        Text(verbatim: role + "  " + first + (addresses.count > 1 ? " +\(addresses.count - 1)" : ""))
          .foregroundStyle(Ink.secondary).lineLimit(1).truncationMode(.middle)
      }
    }
  }
}

private struct MailCorrespondent: View {
  let address: String
  let name: String?
  @State private var contact: CNContact?
  @State private var showing = false

  private var title: String {
    if let contact, let full = CNContactFormatter.string(from: contact, style: .fullName) { return full }
    if let name, !name.isEmpty { return name }
    return address
  }

  var body: some View {
    HStack(spacing: Measure.inset) {
      ContactAvatar(title: title, phone: nil, email: address)
      VStack(alignment: .leading, spacing: Measure.tight) {
        SelectablePassage(AttributedString(title), style: .headline, color: Ink.primary)
        if title != address {
          SelectablePassage(AttributedString(address), style: .subheadline, color: Ink.secondary)
        }
      }
      if let contact {
        Spacer()
        Button("Open contact", systemImage: "person.crop.circle") { showing = true }
          .labelStyle(.iconOnly).frame(minWidth: Measure.hit, minHeight: Measure.hit)
          .accessibilityLabel("Open contact for " + title)
          .sheet(isPresented: $showing) {
            NavigationStack {
              ContactViewer(contact: contact).toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { showing = false } }
              }
            }
          }
      }
    }.task(id: address) {
      contact = nil
      let status = CNContactStore.authorizationStatus(for: .contacts)
      guard status == .authorized || status == .limited else { return }
      let matches = try? CNContactStore().unifiedContacts(
        matching: CNContact.predicateForContacts(matchingEmailAddress: address),
        keysToFetch: [CNContactViewController.descriptorForRequiredKeys(),
                      CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                      CNContactEmailAddressesKey as CNKeyDescriptor])
      if let matches, matches.count == 1, matches[0].emailAddresses.contains(where: {
        ($0.value as String).caseInsensitiveCompare(address) == .orderedSame
      }) { contact = matches[0] }
    }
  }
}

struct NativeLinks: View {
  let item: Item
  let edited: String
  var saveBeforeReview: (() async -> Bool)? = nil
  var onQueued: (() -> Void)? = nil
  @Environment(\.openURL) private var openURL
  @State private var composer = false
  @State private var note = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if item.kind == "event" {
        CalendarLink(item: item) { Label("View in Calendar", systemImage: "calendar") }
      }
      if item.kind != "mail", let address = item.meta?.address, !address.isEmpty {
        PersonLink(
          label: item.meta?.name?.isEmpty == false ? item.meta?.name ?? address : address,
          address: address)
      }
      if let people = item.meta?.people {
        ForEach(Array(Set(people)).sorted(), id: \.self) { email in
          PersonLink(label: email, address: email)
        }
      }
      if let mid = item.meta?.messageID, let link = Self.mailLink(mid) {
        Button("Open original in Mail", systemImage: "envelope.open") {
          openURL(link) { ok in if !ok { note = "Mail couldn’t open this message on this device." }
          }
        }
      }
      if item.kind == "draft", item.meta?.provider == nil, let onQueued, let recipient = item.meta?.recipient,
        !recipient.isEmpty
      {
        Text("To \(recipient)").font(TypeStyle.caption).foregroundStyle(.secondary)
        Button("Review in Mail", systemImage: "envelope") {
          guard MFMailComposeViewController.canSendMail() else {
            note = "Set up Apple Mail on this device first."
            return
          }
          Task {
            if let saveBeforeReview, !(await saveBeforeReview()) { return }
            composer = true
          }
        }.buttonStyle(.glass).disabled(edited.isEmpty).sheet(isPresented: $composer) {
          ComposeMail(recipient: recipient, subject: item.title, bodyText: edited) { result in
            composer = false
            switch result {
            case .sent: onQueued()
            case .saved: note = "Saved in Mail."
            case .cancelled: note = "Cancelled."
            default: note = "Mail didn’t complete the request."
            }
          }.ignoresSafeArea()
        }
        ItemReminder(draft: item.id)
      }
      if !note.isEmpty { Text(note).font(TypeStyle.caption).foregroundStyle(.secondary) }
    }.font(TypeStyle.detail)
  }
  static func mailLink(_ mid: String) -> URL? {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-@_+"))
    guard mid.contains("@"), mid.count < 998, !mid.contains(where: { $0.isWhitespace }),
      let value = mid.addingPercentEncoding(withAllowedCharacters: allowed)
    else { return nil }
    return URL(string: "message://%3C\(value)%3E")
  }
}

/// Only an explicit Schedule tap creates a local, one-off notification.
struct ItemReminder: View {
  private let key: String
  private let discovery: Bool
  @State private var pending: Date?
  @State private var scheduling = false

  init(draft id: String) {
    key = "draft." + id
    discovery = false
  }

  init(discovery id: String) {
    key = "discovery." + id
    discovery = true
  }

  @State private var date = Date().addingTimeInterval(3600)
  @State private var urgent = false
  @State private var note = ""
  var body: some View {
    DisclosureGroup {
      DatePicker("When", selection: $date, in: Date.now...).labelsHidden()
      if discovery {
        Text("One notification on this iPhone. Your calendar stays unchanged.")
          .font(TypeStyle.caption).foregroundStyle(.secondary)
      } else {
        Toggle("Time sensitive", isOn: $urgent).tint(Ink.accent)
        Text("Use for a deadline that needs your attention at that time.")
          .font(TypeStyle.caption).foregroundStyle(.secondary)
      }
      HStack {
        Button(pending == nil ? "Schedule" : "Reschedule") {
          Task { await schedule() }
        }.buttonStyle(.glass)
        if pending != nil {
          Button("Remove") {
            Self.remove(key)
            pending = nil
            note = "Reminder removed."
          }
        }
      }.disabled(scheduling)
      if !note.isEmpty { Text(note).font(TypeStyle.caption) }
    } label: {
      Label {
        if let pending {
          Text("Reminder · \(pending.formatted(date: .abbreviated, time: .shortened))")
        } else {
          Text("Remind me")
        }
      } icon: { Image(systemName: pending == nil ? "bell" : "bell.fill") }
        .frame(minHeight: Measure.hit).font(TypeStyle.filter)
    }
    .task(id: key) {
      let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
      guard let request = requests.first(where: { $0.identifier == key }),
        let time = (request.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate(), !Task.isCancelled, !scheduling
      else { return }
      pending = time
      date = time
      urgent = request.content.interruptionLevel == .timeSensitive
    }
  }

  static func clearAccount() async {
    let center = UNUserNotificationCenter.current()
    func belongsToAccount(_ id: String) -> Bool {
      id.hasPrefix("draft.") || id.hasPrefix("discovery.")
    }
    let pending = await center.pendingNotificationRequests()
    center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter(belongsToAccount))
    let delivered = await center.deliveredNotifications()
    center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier).filter(belongsToAccount))
  }

  static func remove(draft id: String) { remove("draft." + id) }
  static func remove(discovery id: String) { remove("discovery." + id) }

  private static func remove(_ key: String) {
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: [key])
    center.removeDeliveredNotifications(withIdentifiers: [key])
  }

  private func schedule() async {
    guard !scheduling else { return }
    scheduling = true
    defer { scheduling = false }
    let center = UNUserNotificationCenter.current()
    do {
      guard try await center.requestAuthorization(options: [.alert, .sound]) else {
        throw Failure("Notifications are off.")
      }
      let settings = await center.notificationSettings()
      if urgent && settings.timeSensitiveSetting != .enabled {
        throw Failure("Time Sensitive notifications are off in Settings.")
      }
      let content = UNMutableNotificationContent()
      content.title = discovery ? "Discovery reminder" : "Review a draft"
      content.body = discovery ? "Open Bok to revisit this discovery." : "Open Bok to check the reply."
      content.interruptionLevel = urgent ? .timeSensitive : .active
      content.sound = .default
      guard date.timeIntervalSinceNow > 1 else { throw Failure("Choose a future time.") }
      let trigger = UNTimeIntervalNotificationTrigger(
        timeInterval: date.timeIntervalSinceNow, repeats: false)
      try await center.add(
        UNNotificationRequest(identifier: key, content: content, trigger: trigger))
      pending = date
      note = ""
    } catch { note = error.localizedDescription }
  }
}
