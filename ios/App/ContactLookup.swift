import ContactsUI
import ParallaxLogic
import SwiftUI

/// Contacts itself understands region-specific dialling rules. Do not reject
/// its single match by comparing the raw punctuation or domestic prefix again.
@MainActor enum ContactLookup {
  static var allowed: Bool {
    let access = CNContactStore.authorizationStatus(for: .contacts)
    return access == .authorized || access == .limited
  }

  static var keys: [CNKeyDescriptor] {
    [CNContactViewController.descriptorForRequiredKeys(),
     CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
     CNContactGivenNameKey as CNKeyDescriptor, CNContactNicknameKey as CNKeyDescriptor,
     CNContactPhoneNumbersKey as CNKeyDescriptor, CNContactEmailAddressesKey as CNKeyDescriptor]
  }

  static func title(_ card: CNContact) -> String {
    CNContactFormatter.string(from: card, style: .fullName) ?? card.nickname
  }

  static func find(phones: [String] = [], emails: [String] = [], name: String = "") throws -> [CNContact] {
    let store = CNContactStore()
    var matches: [String: CNContact] = [:]
    var fields: [Set<String>] = []
    func add(_ results: [CNContact]) {
      for card in results { matches[card.identifier] = card }
      fields.append(Set(results.map(\.identifier)))
    }
    for number in Set(phones) where number.filter(\.isNumber).count >= 7 {
      let query = CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: number))
      let cards = try store.unifiedContacts(matching: query, keysToFetch: keys)
      let exact = cards.filter { card in
        card.phoneNumbers.contains { $0.value.stringValue.filter(\.isNumber) == number.filter(\.isNumber) }
      }
      add(exact.isEmpty ? cards : exact)
    }
    for email in Set(emails) where !email.isEmpty {
      let query = CNContact.predicateForContacts(matchingEmailAddress: email)
      let cards = try store.unifiedContacts(matching: query, keysToFetch: keys)
      add(cards.filter { card in
        card.emailAddresses.contains { ($0.value as String).caseInsensitiveCompare(email) == .orderedSame }
      })
    }
    if !fields.isEmpty {
      return ContactMatch.candidates(fields).compactMap { matches[$0] }
        .sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }
    }
    let key = ContactMatch.name(name)
    guard key.count >= 2, key.contains(where: \.isLetter) else { return [] }
    let cards = try store.unifiedContacts(
      matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys)
    let full = cards.filter { ContactMatch.name(title($0)) == key }
    if !full.isEmpty { return full }
    return cards.filter {
      ContactMatch.name($0.givenName) == key || ContactMatch.name($0.nickname) == key
    }
  }
}

struct ContactSelection: Identifiable {
  let id = UUID()
  let cards: [CNContact]
  var fromNotebook = false
}

struct ContactSheet: View {
  let selection: ContactSelection
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      Group {
        if selection.cards.count == 1, let card = selection.cards.first {
          viewer(card)
            .navigationBarBackButtonHidden()
            .toolbar {
              ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
            }
        } else {
          List(selection.cards, id: \.identifier) { card in
            NavigationLink { viewer(card) } label: {
              VStack(alignment: .leading, spacing: Measure.tight) {
                Text(ContactLookup.title(card))
                if let value = card.phoneNumbers.first?.value.stringValue {
                  Text(verbatim: value).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
                }
                if let value = card.emailAddresses.first?.value {
                  Text(verbatim: value as String).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
                }
              }
            }
          }.navigationTitle("Matching contacts")
            .toolbar {
              ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
        }
      }
      .navigationBarTitleDisplayMode(.inline)
    }
  }

  private func viewer(_ card: CNContact) -> some View {
    ContactViewer(contact: card)
      .safeAreaInset(edge: .bottom) {
        if !selection.fromNotebook {
          ContactPageLinks(contact: card).padding(.horizontal, Measure.content)
        }
      }
  }
}

/// These links are explicitly chosen on this iPhone. Native identifiers stay local.
@MainActor @Observable final class NotebookLinks {
  private static let key = "bok.linkedPeople"
  private(set) var cards = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]

  func set(_ id: String?, for page: String) {
    cards[page] = id
    UserDefaults.standard.set(cards, forKey: Self.key)
  }

  func clear() {
    cards.removeAll()
    UserDefaults.standard.removeObject(forKey: Self.key)
  }
}

struct NotebookContact: View {
  @Environment(Session.self) private var session
  @Environment(\.dismiss) private var dismiss
  let name: String
  let pageID: String
  let origin: String?
  @State private var cards: [CNContact] = []
  @State private var selection: ContactSelection?
  @State private var checked = false
  @State private var problem: String?

  private var linked: String? { session.notebookLinks.cards[pageID] }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      if let problem { Text(problem).font(TypeStyle.caption).foregroundStyle(Ink.secondary) }
      if checked && cards.isEmpty {
        if linked != nil {
          Button("Remove unavailable link") { session.notebookLinks.set(nil, for: pageID) }
        } else if !ContactLookup.allowed {
          Button("Check iPhone Contacts", systemImage: "person.crop.circle") {
            Task {
              do {
                if try await CNContactStore().requestAccess(for: .contacts) { load() }
                else { problem = "Allow access in Settings to see matching contacts." }
              } catch { problem = error.localizedDescription }
            }
          }
        }
      } else {
        if cards.count > 1 { Text("Which contact belongs to this page?").font(TypeStyle.detail) }
        ForEach(cards, id: \.identifier) { card in
          HStack(spacing: Measure.gap) {
            Button {
              if origin == card.identifier { dismiss() }
              else { selection = ContactSelection(cards: [card], fromNotebook: true) }
            } label: {
              HStack(spacing: Measure.inset) {
                ContactAvatar(title: ContactLookup.title(card), phone: card.phoneNumbers.first?.value.stringValue,
                              email: card.emailAddresses.first?.value as String?)
                VStack(alignment: .leading, spacing: Measure.tight) {
                  Text(ContactLookup.title(card)).font(TypeStyle.headline)
                  Text(reason(card)).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
                  if cards.count > 1, let detail = card.phoneNumbers.first?.value.stringValue ??
                      (card.emailAddresses.first?.value as String?) {
                    Text(verbatim: detail).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
                  }
                }
              }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("Notebook contact")
            Button(linked == nil ? "Link" : "Unlink") {
              session.notebookLinks.set(linked == nil ? card.identifier : nil, for: pageID)
            }.buttonStyle(.glass).frame(minHeight: Measure.hit)
          }
        }
      }
    }
    .task(id: linked) { load() }
    .onChange(of: name) { load() }
    .sheet(item: $selection) { ContactSheet(selection: $0) }
  }

  private func reason(_ card: CNContact) -> String {
    if linked != nil { return "Linked on this iPhone" }
    let key = ContactMatch.name(name)
    if key == ContactMatch.name(card.givenName) { return "Matched by first name" }
    if key == ContactMatch.name(card.nickname) { return "Matched by nickname" }
    return "Matched by full name"
  }

  private func load() {
    checked = true
    problem = nil
    cards = []
    guard ContactLookup.allowed else { return }
    do {
      if let linked {
        cards = [try CNContactStore().unifiedContact(withIdentifier: linked, keysToFetch: ContactLookup.keys)]
      } else {
        cards = try ContactLookup.find(name: name)
      }
    } catch { problem = "This contact is unavailable on your iPhone." }
  }
}
