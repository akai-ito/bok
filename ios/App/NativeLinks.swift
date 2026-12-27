import ContactsUI
import EventKitUI
import MessageUI
import NaturalLanguage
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

struct PersonLink: View {
  let label: String
  let address: String?
  @State private var contacts: [CNContact] = []
  @State private var showing = false
  @State private var errorText = ""
  var body: some View {
    Button {
      Task { await show() }
    } label: {
      Label(label, systemImage: "person.crop.circle").lineLimit(1)
    }
    .sheet(isPresented: $showing) {
      NavigationStack {
        Group {
          if contacts.count == 1 {
            ContactViewer(contact: contacts[0])
          } else {
            List(contacts, id: \.identifier) { contact in
              NavigationLink {
                ContactViewer(contact: contact)
              } label: {
                VStack(alignment: .leading) {
                  Text(CNContactFormatter.string(from: contact, style: .fullName) ?? label)
                  if let value = contact.emailAddresses.first?.value {
                    Text(value as String).font(TypeStyle.caption).foregroundStyle(.secondary)
                  }
                }
              }
            }.navigationTitle("Choose a contact")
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
      if let address, !address.isEmpty {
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

struct NativeLinks: View {
  let item: Item
  let edited: String
  var saveBeforeReview: (() async -> Bool)? = nil
  var onQueued: (() -> Void)? = nil
  @Environment(\.openURL) private var openURL
  @State private var composer = false
  @State private var note = ""
  @State private var mentions: [String] = []
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if item.kind == "event" {
        CalendarLink(item: item) { Label("View in Calendar", systemImage: "calendar") }
      }
      if item.kind == "message" {
        PersonLink(label: item.title, address: nil)
      }
      if let address = item.meta?.address, !address.isEmpty {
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
        DraftReminder(item: item)
      }
      if !mentions.isEmpty {
        DisclosureGroup("People mentioned") {
          ForEach(mentions, id: \.self) { name in
            PersonLink(label: name, address: nil).padding(.top, 7)
          }
        }
      }
      if !note.isEmpty { Text(note).font(TypeStyle.caption).foregroundStyle(.secondary) }
    }.font(TypeStyle.detail).task(id: item.id) {
      guard item.kind != "message", item.meta?.restricted != true else { return }
      mentions = await Self.names(String(item.body.prefix(5000)))
    }
  }
  @concurrent static func names(_ text: String) async -> [String] {
    let tagger = NLTagger(tagSchemes: [.nameType])
    tagger.string = text
    var names: [String] = []
    tagger.enumerateTags(
      in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
      options: [.omitPunctuation, .omitWhitespace, .joinNames]
    ) { tag, range in
      let name = String(text[range])
      if tag == .personalName && !names.contains(name) { names.append(name) }
      return names.count < 6
    }
    return names
  }
  static func mailLink(_ mid: String) -> URL? {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-@_+"))
    guard mid.contains("@"), mid.count < 998, !mid.contains(where: { $0.isWhitespace }),
      let value = mid.addingPercentEncoding(withAllowedCharacters: allowed)
    else { return nil }
    return URL(string: "message://%3C\(value)%3E")
  }
}

struct DraftReminder: View {
  let item: Item
  @State private var date = Date().addingTimeInterval(3600)
  @State private var urgent = false
  @State private var note = ""
  var body: some View {
    DisclosureGroup("Remind me") {
      DatePicker("When", selection: $date, in: Date.now...).labelsHidden()
      Toggle("Time sensitive", isOn: $urgent).tint(Ink.accent)
      Text("Use for a deadline that needs your attention at that time.").font(TypeStyle.caption)
        .foregroundStyle(.secondary)
      HStack {
        Button("Schedule") { Task { await schedule() } }.buttonStyle(.glass)
        Button("Remove") {
          Self.remove(item.id)
          note = "Reminder removed."
        }
      }
      if !note.isEmpty { Text(note).font(TypeStyle.caption) }
    }
  }
  static func remove(_ id: String) {
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: ["draft." + id])
    center.removeDeliveredNotifications(withIdentifiers: ["draft." + id])
  }
  func schedule() async {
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
      content.title = "Review a draft"
      content.body = "Open Parallax to check the reply."
      content.userInfo = ["draft": item.id]
      content.interruptionLevel = urgent ? .timeSensitive : .active
      content.sound = .default
      guard date.timeIntervalSinceNow > 1 else { throw Failure("Choose a future time.") }
      let trigger = UNTimeIntervalNotificationTrigger(
        timeInterval: date.timeIntervalSinceNow, repeats: false)
      try await center.add(
        UNNotificationRequest(identifier: "draft." + item.id, content: content, trigger: trigger))
      note = "Scheduled for " + date.formatted(date: .abbreviated, time: .shortened)
    } catch { note = error.localizedDescription }
  }
}
