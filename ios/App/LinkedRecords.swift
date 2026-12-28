import ContactsUI
import ParallaxLogic
import SwiftUI

/// A result can open a native card only after an unambiguous identifier match.
/// A shared name alone never silently joins a notebook and someone’s contact.
struct ContactRecord: View {
  @Environment(Session.self) private var session
  let item: Item
  @State private var contact: CNContact?
  @State private var checked = false
  @State private var pages: [PageSummary] = []
  private var phone: String? { field("phone") }
  private var email: String? { field("email") }

  private func field(_ key: String) -> String? {
    item.meta?.fields?.first { $0.field == key && !$0.value.isEmpty }?.value
  }

  var body: some View {
    Group {
      if let contact {
        ContactViewer(contact: contact)
      } else if checked {
        ScrollView {
          VStack(alignment: .leading, spacing: Measure.content) {
            ContactAvatar(item: item, diameter: 68)
            ReadingHeading(item.title, eyebrow: item.source)
            let fields = item.meta?.fields ?? []
            ForEach(["nickname", "job", "company", "phone", "email", "website", "birthday",
                     "address", "social", "instant_message", "note"], id: \.self) { key in
              let values = fields.filter { $0.field == key && !$0.value.isEmpty }.map(\.value)
              if !values.isEmpty {
                VStack(alignment: .leading, spacing: Measure.tight) {
                  Text(key.replacingOccurrences(of: "_", with: " ").capitalized)
                    .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
                  SelectablePassage(AttributedString(values.joined(separator: "\n")))
                }
              }
            }
            PersonLink(label: item.title, address: email, phone: phone,
                       confirmName: phone == nil && email == nil, buttonTitle: "Find in Contacts")
              .buttonStyle(.glass)
          }.frame(maxWidth: .infinity, alignment: .leading).padding(Measure.gutter)
        }
      } else {
        LoadingRows("Opening contact").padding(Measure.gutter)
      }
    }
    .readingPage().navigationTitle("Contact").navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(contact != nil)
    .safeAreaInset(edge: .bottom) {
      HStack {
        pageLinks
        Button("Attach in Bok", systemImage: "paperclip") { session.ask(about: item) }
          .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large)
      }.padding(.horizontal, Measure.content)
    }
    .navigationDestination(item: $selected) { pageID in
      if let connection = session.connection {
        MemoryPage(connection: connection, id: pageID)
      }
    }
    .task(id: item.id) { await resolve() }
  }

  @ViewBuilder private var pageLinks: some View {
    if !pages.isEmpty, let connection = session.connection {
      if pages.count == 1, let page = pages.first {
        NavigationLink {
          MemoryPage(connection: connection, id: page.id)
        } label: {
          Label("Possible page · " + page.title, systemImage: "book.closed")
            .font(TypeStyle.filter).lineLimit(2).frame(minHeight: Measure.hit)
        }.buttonStyle(.glass).accessibilityIdentifier("Possible page")
      } else {
        Menu {
          ForEach(pages) { page in
            Button(page.title) { selected = page.id }
          }
        } label: {
          Label("Possible notebook pages", systemImage: "book.closed")
            .font(TypeStyle.filter).frame(minHeight: Measure.hit)
        }.buttonStyle(.glass)
      }
    }
  }

  private func resolve() async {
    contact = await Self.exactCard(phone: phone, email: email)
    checked = true
    guard let connection = session.connection,
      let first = item.title.split(whereSeparator: \.isWhitespace).first, first.count >= 2
    else { return }
    let matches: [PageSummary]? = try? await connection.fetch("memory/pages", params: ["q": String(first)])
    guard session.connection == connection, !Task.isCancelled else { return }
    pages = (matches ?? []).filter {
      $0.folder?.lowercased() == "people" &&
        ($0.title.localizedCaseInsensitiveCompare(item.title) == .orderedSame ||
          $0.title.localizedCaseInsensitiveCompare(String(first)) == .orderedSame)
    }
  }

  @State private var selected: String?

  @MainActor private static func exactCard(phone: String?, email: String?) async -> CNContact? {
    let access = CNContactStore.authorizationStatus(for: .contacts)
    guard access == .authorized || access == .limited else { return nil }
    let book = CNContactStore()
    let keys: [CNKeyDescriptor] = [CNContactViewController.descriptorForRequiredKeys(),
      CNContactEmailAddressesKey as CNKeyDescriptor, CNContactPhoneNumbersKey as CNKeyDescriptor]
    var matches: [String: CNContact] = [:]
    if let email {
      let query = CNContact.predicateForContacts(matchingEmailAddress: email)
      guard let cards = try? book.unifiedContacts(matching: query, keysToFetch: keys) else { return nil }
      for card in cards where card.emailAddresses.contains(where: {
        ($0.value as String).caseInsensitiveCompare(email) == .orderedSame
      }) { matches[card.identifier] = card }
    }
    if let phone, phone.filter(\.isNumber).count >= 7 {
      let query = CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phone))
      guard let cards = try? book.unifiedContacts(matching: query, keysToFetch: keys) else { return nil }
      for card in cards where card.phoneNumbers.contains(where: {
        $0.value.stringValue.filter(\.isNumber) == phone.filter(\.isNumber)
      }) { matches[card.identifier] = card }
    }
    return matches.count == 1 ? matches.values.first : nil
  }
}

struct EventRecord: View {
  @Environment(Session.self) private var session
  let item: Item

  private var day: String {
    LibraryGroup.date(item.date)?.formatted(.dateTime.weekday(.wide).day().month(.wide).year()) ?? item.date
  }

  private var timing: String {
    if item.date.count == 10 { return "All day" }
    guard let start = LibraryGroup.date(item.date) else { return item.date }
    let time = start.formatted(date: .omitted, time: .shortened)
    let zone = TimeZone.autoupdatingCurrent
    let here = zone.abbreviation(for: start) ?? zone.identifier
    guard let end = LibraryGroup.date(item.meta?.end ?? "") else { return time + " " + here }
    let same = Calendar.current.isDate(start, inSameDayAs: end)
    let then = zone.abbreviation(for: end) ?? zone.identifier
    let finish = end.formatted(date: same ? .omitted : .abbreviated, time: .shortened)
    return time + (here == then ? "" : " " + here) + " – " + finish + " " + then
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Measure.gutter) {
        ReadingHeading(item.title, eyebrow: day)
        VStack(alignment: .leading, spacing: Measure.content) {
          Label(timing, systemImage: "clock").font(TypeStyle.headline)
          if let location = item.meta?.location, !location.isEmpty {
            Divider()
            HStack(alignment: .top, spacing: Measure.inset) {
              Image(systemName: "mappin.and.ellipse").foregroundStyle(Ink.Data.water)
              SelectablePassage(MailText.linked(location), style: .subheadline)
            }
          }
          if let status = item.meta?.status, !status.isEmpty {
            Text(status.capitalized).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(Measure.content)
        .background(Ink.surface, in: .rect(cornerRadius: Measure.cardRadius))
        if item.meta?.uid != nil {
          CalendarLink(item: item) {
            Label("View in Calendar", systemImage: "calendar").font(TypeStyle.filter)
              .frame(minHeight: Measure.hit).foregroundStyle(Ink.Data.water)
          }
        }
        if let notes = item.meta?.notes, !notes.isEmpty {
          SelectablePassage(MailText.linked(notes))
        } else if item.meta?.location == nil && !item.body.isEmpty {
          item.readingBody
        }
        if let people = item.meta?.people, !people.isEmpty {
          Text("Attendees").font(TypeStyle.headline)
          ForEach(Array(Set(people)).sorted(), id: \.self) { email in
            PersonLink(label: email, address: email)
          }
        }
        Button("Ask about this") { session.ask(about: item) }.buttonStyle(.glass)
      }.frame(maxWidth: .infinity, alignment: .leading).padding(Measure.gutter)
    }.readingPage().navigationTitle("Event").navigationBarTitleDisplayMode(.inline)
  }
}
