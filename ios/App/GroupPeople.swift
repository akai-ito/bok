import ParallaxLogic
import SwiftUI

/// Shows speakers evidenced by synced messages. A name without an identifier
/// is not a unique participant or evidence of present-day group membership.
struct GroupPeople: View {
  private struct Senders: Decodable, Sendable {
    struct Person: Decodable, Identifiable, Sendable {
      let id: String
      let name, phone: String?
    }
    let people: [Person]
    let names: [String]
  }

  let id, title, source: String
  @Environment(Session.self) private var session
  @State private var senders: Senders?
  @State private var pages: [PageSummary] = []
  @State private var issue: String?
  @State private var pageIssue = false

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: Measure.inset) {
        HStack(spacing: Measure.inset) {
          ContactAvatar(title: title, phone: nil, chat: id, group: true, diameter: 64)
          ReadingHeading(title, eyebrow: source)
        }
        if let connection = session.connection {
          ForEach(pages) { page in
            NavigationLink {
              MemoryPage(connection: connection, id: page.id)
            } label: {
              NotebookCard(page: page, term: "")
            }.buttonStyle(ReadingPress()).accessibilityHint("Open group notebook page")
          }
        }
        if pageIssue {
          Button("Retry notebook") { Task { await loadPages() } }
        }
        Text("People in synced messages").font(TypeStyle.headline)
          .accessibilityAddTraits(.isHeader).padding(.top, Measure.gap)
        Text("These people have posted here. Members who haven’t posted may be missing, and some people may have left.")
          .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        if let senders {
          ForEach(senders.people) { sender in
            if let name = sender.name ?? sender.phone {
              HStack {
                PersonLink(label: name, address: nil, phone: sender.phone, avatar: true)
                  .labelStyle(.titleOnly).font(TypeStyle.label)
                Spacer(minLength: 0)
                if let phone = sender.phone, phone != name {
                  Text(verbatim: phone).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
                }
              }
            }
          }
          if !senders.names.isEmpty {
            Text("Names only").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            ForEach(senders.names, id: \.self) { name in
              PersonLink(label: name, address: nil, avatar: true).labelStyle(.titleOnly)
            }
          }
          if senders.people.isEmpty && senders.names.isEmpty {
            Text("No other senders identified.").foregroundStyle(Ink.secondary)
          }
        } else if let issue {
          Text(issue).foregroundStyle(Ink.warning)
          Button("Try again") { Task { await loadSenders() } }
        } else {
          LoadingRows("Finding senders", count: 3)
        }
      }.padding(Measure.gutter)
    }
    .readingPage().navigationTitle("Group details").navigationBarTitleDisplayMode(.inline)
    .task(id: id) { await loadSenders() }
    .task(id: title) { await loadPages() }
  }

  private func loadSenders() async {
    guard let connection = session.connection else { return }
    issue = nil
    do {
      let value: Senders = try await connection.fetch("conversations/" + id + "/senders")
      guard !Task.isCancelled, session.connection == connection else { return }
      senders = value
    } catch {
      if !Task.isCancelled { issue = error.localizedDescription }
    }
  }

  private func loadPages() async {
    guard let connection = session.connection, title.count > 1 else { return }
    pageIssue = false
    do {
      let results: [PageSummary] = try await connection.fetch("memory/pages", params: ["q": title])
      guard !Task.isCancelled, session.connection == connection else { return }
      pages = results.filter {
        !$0.journal && $0.section != "People" && ContactMatch.name($0.title) == ContactMatch.name(title)
      }
    } catch {
      if !Task.isCancelled { pageIssue = true }
    }
  }
}
