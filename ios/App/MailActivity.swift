import SwiftUI

struct MailActivity: View {
  private struct Review: Decodable, Sendable {
    let date, title, source, status: String
    let actions: [String]
  }
  private struct Activity: Decodable, Sendable {
    let enabled: Bool
    let reviews: [Review]
  }
  @Environment(Session.self) private var session
  @State private var report: Activity?
  @State private var problem: String?

  var body: some View {
    List {
      Section {
        NavigationLink {
          IndexPage(page: .mail).navigationTitle("Recent mail")
        } label: {
          Label("Recent mail", systemImage: "tray")
        }
        NavigationLink { AccountDrafts() } label: {
          Label("Account drafts", systemImage: "doc")
        }
        NavigationLink { MailboxSearch() } label: {
          Label("Search mailbox folders", systemImage: "folder")
        }
      } footer: {
        Text("Recent mail includes sent, archived and filed messages. Reading here leaves unread mail unread.")
      }
      Section {
        NavigationLink {
          IndexPage(page: .draft).navigationTitle("Replies to review")
        } label: {
          Label("Replies to review", systemImage: "square.and.pencil")
        }.badge(session.drafts.count)
      } footer: {
        Text("These replies are still in Bok. Drafts saved to a mailbox appear in Account drafts.")
      }
      if let problem {
        Text(problem).foregroundStyle(Ink.warning)
        Button("Try again") { Task { await load() } }
      } else if let report {
        Section {
          Label(report.enabled ? "Automatic review is on" : "Automatic review is off",
                systemImage: report.enabled ? "envelope.badge" : "pause.circle")
            .foregroundStyle(report.enabled ? Ink.success : Ink.secondary)
        } footer: {
          Text("Bok learns from older mail without reorganizing it. Ask in chat to review older messages.")
        }
        Section {
          if report.reviews.isEmpty {
            Text("No new mail queued for review yet.").foregroundStyle(Ink.secondary)
          }
          ForEach(report.reviews.indices, id: \.self) { index in
            let review = report.reviews[index]
            MailReviewRow(
              title: review.title, source: review.source, queued: LibraryGroup.date(review.date),
              status: review.status, actions: review.actions)
          }
        } header: {
          VStack(alignment: .leading, spacing: Measure.tight) {
            Text("Review activity").font(TypeStyle.readingRow).foregroundStyle(Ink.primary)
            Text("Times show when Bok queued each review, in your local time.")
              .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          }.textCase(nil)
        }.listRowBackground(Color.clear)
      } else {
        LoadingRows("Checking mail activity").listRowBackground(Color.clear)
      }
    }
    .scrollContentBackground(.hidden).readingPage()
    .navigationTitle("Mail").navigationBarTitleDisplayMode(.inline)
    .task { await load() }.refreshable { await load() }
  }

  private func load() async {
    guard let c = session.connection else { problem = "Connect to Bok to check mail activity."; return }
    do {
      let current: Activity = try await c.fetch("mail/activity")
      guard session.connection == c else { return }
      report = current
      problem = nil
    } catch { if !Task.isCancelled { problem = error.localizedDescription } }
  }
}
