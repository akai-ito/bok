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
  @State private var choices: [CNContact] = []
  @State private var selection: ContactSelection?

  private func values(_ key: String) -> [String] {
    item.meta?.fields?.filter { $0.field == key && !$0.value.isEmpty }.map(\.value) ?? []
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
            if choices.count > 1 {
              Button("Review matching contacts") { selection = ContactSelection(cards: choices) }
                .buttonStyle(.glass)
            } else {
              PersonLink(label: item.title, address: values("email").first, phone: values("phone").first,
                         buttonTitle: "Find in Contacts").buttonStyle(.glass)
            }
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
        if let contact { ContactPageLinks(contact: contact, alias: item.title) }
        Button("Attach in Bok", systemImage: "paperclip") { session.ask(about: item) }
          .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large)
      }.padding(.horizontal, Measure.content)
    }
    .sheet(item: $selection) { ContactSheet(selection: $0) }
    .task(id: item.id) { await resolve() }
  }

  private func resolve() async {
    if ContactLookup.allowed {
      choices = (try? ContactLookup.find(phones: values("phone"), emails: values("email"), name: item.title)) ?? []
      contact = choices.count == 1 ? choices.first : nil
    }
    checked = true
  }
}

/// All routes to a native card share the same notebook links.
struct ContactPageLinks: View {
  @Environment(Session.self) private var session
  let contact: CNContact
  var alias: String?
  @State private var suggestions: [PageSummary] = []
  @State private var selected: PageSummary?
  @State private var failed = false

  private var pages: [PageSummary] {
    return suggestions.filter { page in
      if let id = session.notebookLinks.cards[page.id] { return contact.identifier == id }
      let title = ContactMatch.name(page.title)
      return !title.isEmpty && (title == ContactMatch.name(alias ?? "") ||
        title == ContactMatch.name(contact.nickname) ||
        title == ContactMatch.name(contact.givenName) || title == ContactMatch.name(ContactLookup.title(contact)))
    }
  }

  @ViewBuilder var body: some View {
    HStack(spacing: 0) {
      if failed {
        Button("Retry notebook", systemImage: "arrow.clockwise") { Task { await load() } }
      } else if !pages.isEmpty, session.connection != nil {
        if pages.count == 1, let page = pages.first {
          Button { selected = page } label: {
            Label((session.notebookLinks.cards[page.id] == nil ? "Notebook · " : "Linked · ") + page.title, systemImage: "book.closed")
              .font(TypeStyle.filter).lineLimit(2).frame(minHeight: Measure.hit)
          }.buttonStyle(.glass).accessibilityIdentifier("Notebook page")
        } else {
          Menu {
            ForEach(pages) { page in
              Button(page.title) { selected = page }
            }
          } label: {
            Label("Notebook pages", systemImage: "book.closed")
              .font(TypeStyle.filter).frame(minHeight: Measure.hit)
          }.buttonStyle(.glass)
        }
      }
    }
    // Keep the native contact controller's navigation items intact when returning.
    .sheet(item: $selected) { page in
      if let connection = session.connection {
        NavigationStack {
          MemoryPage(connection: connection, id: page.id, originContactID: contact.identifier)
            .toolbar {
              ToolbarItem(placement: .topBarLeading) {
                Button("Back to contact", systemImage: "chevron.left") { selected = nil }
                  .labelStyle(.iconOnly)
              }
            }
        }
      }
    }
    .task(id: contact.identifier) { await load() }
  }

  private func load() async {
    suggestions = []
    failed = false
    guard let connection = session.connection else { return }
    do {
      let matches: [PageSummary] = try await connection.fetch("memory/pages")
      guard session.connection == connection, !Task.isCancelled else { return }
      suggestions = matches.filter { $0.section == "People" }
    } catch {
      if !Task.isCancelled, session.connection == connection { failed = true }
    }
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
