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
          IndexPage(page: .draft).navigationTitle("Drafts")
        } label: {
          Label("Review drafts", systemImage: "square.and.pencil")
        }.badge(session.drafts.count)
        NavigationLink {
          IndexPage(page: .mail).navigationTitle("Recent mail")
        } label: {
          Label("Recent mail", systemImage: "tray")
        }
        NavigationLink { MailboxSearch() } label: {
          Label("Search mailbox folders", systemImage: "folder")
        }
      } footer: {
        Text("Recent mail checks Inbox and Sent directly. Opening a message keeps its read status.")
      }
      if let problem {
        Text(problem).foregroundStyle(Ink.warning)
        Button("Try again") { Task { await load() } }
      } else if let report {
        Section("What Bok reviewed") {
          Label(report.enabled ? "Reviewing new mail" : "Automatic review is off",
                systemImage: report.enabled ? "envelope.badge" : "pause.circle")
          Text("Bok learns from older mail without reorganizing it. Ask in chat to review older messages. Each account controls which changes are allowed.")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
        Section("Latest reviews") {
          if report.reviews.isEmpty {
            Text("No new mail reviewed yet.").foregroundStyle(Ink.secondary)
          }
          ForEach(report.reviews.indices, id: \.self) { index in
            let review = report.reviews[index]
            VStack(alignment: .leading, spacing: Measure.gap) {
              HStack {
                Text(review.source)
                Spacer()
                if let date = LibraryGroup.date(review.date) { Text(date, style: .relative) }
              }.font(TypeStyle.caption).foregroundStyle(Ink.secondary)
              Text(verbatim: review.title).font(TypeStyle.label)
              if review.status != "complete" {
                Text(review.status.capitalized).font(TypeStyle.detail).foregroundStyle(Ink.warning)
              } else if review.actions.isEmpty {
                Text("Reviewed without a mailbox change").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
              }
              ForEach(review.actions.indices, id: \.self) { i in
                Text(verbatim: review.actions[i]).font(TypeStyle.detail)
              }
            }.padding(.vertical, Measure.tight)
          }
        }
      } else { ProgressView("Checking mail activity") }
    }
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
