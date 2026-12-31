import SwiftUI

private struct AttachmentArchive: Decodable, Identifiable, Sendable {
  enum Mode: String, Decodable, CaseIterable {
    case onDemand = "on_demand"
    case new, all

    var label: String {
      switch self {
      case .onDemand: "On demand"
      case .new: "New files"
      case .all: "All available"
      }
    }
  }

  let provider: String
  let mode: Mode
  let files, pending, gaps: Int
  let bytes, totalBytes: Int64
  enum CodingKeys: String, CodingKey {
    case provider, mode, files, pending, gaps, bytes, paused, scanning
    case totalBytes = "total_bytes"
  }
  let paused, scanning: Bool
  var id: String { provider }
  var name: String { SetupState.Account.title(for: provider) }
}

struct AttachmentStorage: View {
  let connection: Connection
  var provider: String?
  @Environment(Session.self) private var session
  @State private var accounts: [AttachmentArchive]?
  @State private var usedBytes: Int64 = 0
  @State private var working = false
  @State private var problem: String?
  @State private var confirmation: AttachmentArchive?

  var body: some View {
    Form {
      if let problem {
        Section {
          Text(problem).foregroundStyle(Ink.warning)
          Button("Try again") { Task { await refresh() } }
        }
      }
      if let accounts {
        if accounts.isEmpty {
          ContentUnavailableView(
            "No connected accounts", systemImage: "paperclip",
            description: Text("Connect mail or messages to keep attachments on your server."))
        } else {
          Section {
            LabeledContent(
              "On your server", value: size(usedBytes))
            if accounts.contains(where: \.paused) {
              Label("Downloads paused. Your server is low on storage.", systemImage: "externaldrive.badge.exclamationmark")
                .foregroundStyle(Ink.warning)
            }
          } footer: {
            Text("Choose whether to download files when you need them, keep new incoming and sent attachments from now on, or include older messages too. Existing downloads stay on the server.")
          }
          ForEach(accounts) { account in
            Section {
              Picker(
                "Download",
                selection: Binding(
                  get: { account.mode },
                  set: { mode in
                    guard account.mode != mode else { return }
                    if mode == .all { confirmation = account }
                    else { Task { await change(account, to: mode) } }
                  })
              ) {
                ForEach(AttachmentArchive.Mode.allCases, id: \.self) { mode in
                  Text(mode.label).tag(mode)
                }
              }
              .accessibilityIdentifier("Attachment download " + account.provider)
              LabeledContent("Files", value: account.files.formatted())
              if accounts.count > 1 { LabeledContent("Storage", value: size(account.bytes)) }
              if account.scanning {
                Label("Checking older mail", systemImage: "envelope.badge.clock")
                  .foregroundStyle(Ink.secondary)
              }
              if account.pending > 0 {
                LabeledContent("Pending", value: account.pending.formatted())
              }
              if account.gaps > 0 {
                LabeledContent("Couldn’t download", value: account.gaps.formatted())
                  .foregroundStyle(Ink.warning)
              }
            } header: {
              Text(account.name)
            }
          }
        }
      } else if problem == nil {
        WorkingLabel(title: "Checking storage")
      }
    }
    .disabled(working)
    .navigationTitle("Attachment storage")
    .navigationBarTitleDisplayMode(.inline)
    .scrollContentBackground(.hidden).background(Ink.canvas)
    .task(id: session.account) { await refresh() }
    .refreshable { await refresh() }
    .confirmationDialog(
      "Include older attachments?",
      isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
      titleVisibility: .visible, presenting: confirmation
    ) { account in
      Button("Download all available") { Task { await change(account, to: .all) } }
    } message: { account in
      Text("Bok will keep available files from past and future \(account.name) messages on your server. This can use a lot of storage. Some files may no longer be available.")
    }
  }

  private func size(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file))
  }

  private func refresh() async {
    guard !working, session.connection == connection else { return }
    working = true
    defer { working = false }
    do {
      let all: [AttachmentArchive] = try await connection.fetch("files/archive")
      guard session.connection == connection, !Task.isCancelled else { return }
      accounts = all.filter { provider == nil || $0.provider == provider }
      if let account = accounts?.first {
        // A file may be shared across accounts. The server counts each copy once.
        usedBytes = provider == nil ? account.totalBytes : account.bytes
      }
      problem = nil
    } catch {
      if !Task.isCancelled {
        accounts = nil
        problem = error.localizedDescription
      }
    }
  }

  private func change(_ account: AttachmentArchive, to mode: AttachmentArchive.Mode) async {
    guard !working, session.connection == connection else { return }
    working = true
    defer { working = false }
    do {
      let saved: AttachmentArchive = try await connection.fetch(
        "files/archive/" + account.provider, method: "PUT",
        json: JSONEncoder().encode(["mode": mode.rawValue]))
      guard session.connection == connection else { return }
      usedBytes = provider == nil ? saved.totalBytes : saved.bytes
      accounts = accounts?.map { $0.provider == saved.provider ? saved : $0 }
      problem = nil
    } catch {
      if session.connection == connection { problem = error.localizedDescription }
    }
  }
}
