import SwiftUI
import UniformTypeIdentifiers

private struct Provider: Decodable, Identifiable {
  let id, title: String
}

private struct MailFile: Decodable, Identifiable {
  let part: Int
  let name, mime: String
  var id: Int { part }
}

private struct FilePreview: Decodable {
  let text, image: String?
  let truncated: Bool?
  let bytes: Int
}

private struct ReplyReview: Decodable {
  let sender, to, cc, subject, body, confirmation: String
  let files: [MailFile]
}

private struct MailSave: Decodable {
  let saved: Bool
  let folder: String
}

extension Connection {
  func mailbox<T: Decodable & Sendable>(
    _ path: String, body: [String: Any] = [:],
    params: [String: String] = [:]
  ) async throws -> T {
    let payload = try JSONSerialization.data(withJSONObject: body)
    let req = try request("mail/" + path, "POST", payload, params: params)
    let (data, response) = try await Self.session.data(for: req)
    if let http = response as? HTTPURLResponse, [409, 502].contains(http.statusCode),
      let detail = try? JSONDecoder().decode([String: String].self, from: data)["detail"]
    {
      throw Failure(detail)
    }
    try check(response)
    return try JSONDecoder().decode(T.self, from: data)
  }
}

/// The correspondent and the current folder are more useful than a full subject in a list.
struct RecentMailRow: View {
  let item: Item
  @Environment(\.dynamicTypeSize) private var size

  private var outbound: Bool { item.meta?.outgoing == true || item.meta?.isDraft == true }
  private var address: String? { outbound ? item.meta?.to?.first : item.meta?.address }
  private var person: String {
    if outbound { return address ?? "No recipient" }
    return [item.meta?.name, address, item.meta?.sender].compactMap { $0 }
      .first { !$0.isEmpty } ?? "Unknown sender"
  }
  private var mailbox: String {
    guard let name = item.meta?.folder, !name.isEmpty else { return item.source }
    let provider = item.source.split(separator: " ").first.map(String.init) ?? item.source
    return provider + " · " + (name.uppercased() == "INBOX" ? "Inbox" : name)
  }

  var body: some View {
    HStack(alignment: .top, spacing: Measure.inset) {
      if !size.isAccessibilitySize {
        ContactAvatar(title: person, phone: nil, email: address, diameter: 34)
      }
      VStack(alignment: .leading, spacing: Measure.tight) {
        let layout = size.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: Measure.tight))
          : AnyLayout(HStackLayout(spacing: Measure.gap))
        layout {
          HStack(spacing: Measure.tight) {
            if !outbound && item.meta?.seen == false {
              Circle().fill(Ink.Data.water).frame(width: Measure.gap, height: Measure.gap)
                .accessibilityLabel("Unread")
            }
            if item.meta?.flagged == true {
              Image(systemName: "flag.fill").font(TypeStyle.caption)
                .foregroundStyle(Ink.Figure.gold).accessibilityLabel("Flagged")
            }
            Text(verbatim: outbound && address != nil ? "To " + person : person)
              .font(TypeStyle.headline).foregroundStyle(Ink.primary)
              .lineLimit(size.isAccessibilitySize ? nil : 1)
          }.frame(maxWidth: .infinity, alignment: .leading)
          if let date = LibraryGroup.date(item.date) {
            Text(date, style: Calendar.current.isDateInToday(date) ? .time : .date)
              .font(TypeStyle.caption).foregroundStyle(Ink.secondary).fixedSize()
          }
        }
        Text(verbatim: item.displayTitle).font(TypeStyle.cardTitle).foregroundStyle(Ink.primary)
          .lineLimit(size.isAccessibilitySize ? nil : 1)
        let preview = item.displayPreview
        if !preview.isEmpty {
          Text(verbatim: preview).font(TypeStyle.detail).foregroundStyle(Ink.passage)
            .lineLimit(size.isAccessibilitySize ? 3 : 1)
        }
        Text(verbatim: mailbox).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          .lineLimit(size.isAccessibilitySize ? nil : 1)
      }
    }
    .padding(.vertical, Measure.inset).frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle()).accessibilityElement(children: .combine)
  }
}

struct AccountDrafts: View {
  @Environment(Session.self) private var session
  @State private var providers: [Provider]?
  @State private var problem: String?

  var body: some View {
    List {
      if let problem {
        Text(problem).foregroundStyle(Ink.warning)
        Button("Try again") { Task { await load() } }
      } else if let providers {
        if providers.isEmpty {
          Text("No mail accounts connected.").foregroundStyle(Ink.secondary)
        } else {
          Text("These drafts are already in your mail accounts. Edit or send them in Mail.")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary).listRowBackground(Color.clear)
          ForEach(providers) { provider in
            DraftFolder(provider: provider)
          }
        }
      } else {
        LoadingRows("Checking accounts").listRowBackground(Color.clear)
      }
    }
    .scrollContentBackground(.hidden).readingPage()
    .navigationTitle("Account drafts").navigationBarTitleDisplayMode(.inline)
    .task(id: session.connection?.address) { await load() }
    .refreshable { await load() }
  }

  private func load() async {
    providers = nil
    problem = nil
    guard let c = session.connection else { problem = "Connect to Bok to check drafts."; return }
    do {
      let accounts: [Provider] = try await c.fetch("mail/accounts")
      guard session.connection == c, !Task.isCancelled else { return }
      providers = accounts
    } catch { if !Task.isCancelled { problem = error.localizedDescription } }
  }
}

private struct DraftFolder: View {
  let provider: Provider
  @Environment(Session.self) private var session
  @State private var rows: [Item] = []
  @State private var problem: String?
  @State private var busy = false
  @State private var loaded = false
  @State private var more = false

  var body: some View {
    Section(provider.title) {
      ForEach(rows) { item in
        NavigationLink {
          ItemPage(item: item) { update in
            if let update {
              rows = rows.map { $0.id == item.id ? update : $0 }
            } else {
              rows.removeAll { $0.id == item.id }
            }
          }
        } label: {
          RecentMailRow(item: item)
        }.listRowInsets(.vertical, 0)
      }
      if busy {
        WorkingLabel(title: "Checking " + provider.title)
      } else if let problem {
        Text(problem).foregroundStyle(Ink.warning)
        Button("Try again") { Task { await load() } }
      } else if more {
        Button("Earlier drafts") { Task { await load() } }
      } else if loaded && rows.isEmpty {
        Text("No account drafts").foregroundStyle(Ink.secondary)
      }
    }.listRowBackground(Color.clear)
    .task { if !loaded { await load() } }
  }

  private func load() async {
    guard let c = session.connection, !busy else { return }
    busy = true
    problem = nil
    defer { busy = false }
    do {
      var body: [String: Any] = ["provider": provider.id, "folder": NSNull()]
      if let before = rows.last?.id { body["before"] = before }
      let found: [Item] = try await c.mailbox("search", body: body)
      guard c == session.connection, !Task.isCancelled else { return }
      rows += found
      more = found.count == 30
      loaded = true
    } catch { if !Task.isCancelled { problem = error.localizedDescription } }
  }
}

struct MailboxSearch: View {
  @Environment(Session.self) private var session
  @State private var providers: [Provider] = []
  @State private var provider = ""
  @State private var folders: [String] = []
  @State private var folder = ""
  @State private var query = ""
  @State private var results: [Item] = []
  @State private var problem: String?
  @State private var busy = false
  @State private var more = false
  @State private var submitted: String?
  @State private var before: String?

  var body: some View {
    List {
      Section {
        Picker("Account", selection: $provider) {
          Text("Choose").tag("")
          ForEach(providers) { Text($0.title).tag($0.id) }
        }
        Picker("Folder", selection: $folder) {
          Text("Choose").tag("")
          ForEach(folders, id: \.self) { Text($0).tag($0) }
        }.disabled(folders.isEmpty)
        TextField("Words, subject or sender", text: $query)
          .textInputAutocapitalization(.never).autocorrectionDisabled()
          .submitLabel(.search).onSubmit { Task { await search() } }
        Button(query.isEmpty ? "Browse folder" : "Search mailbox", systemImage: "magnifyingglass") {
          Task { await search() }
        }.disabled(folder.isEmpty)
      } footer: {
        Text("Searches the account directly, including older mail. Reading here keeps mail unread.")
      }.disabled(busy)
      if busy {
        if results.isEmpty {
          LoadingRows(folder.isEmpty ? "Checking folders" : "Checking mailbox")
        } else {
          WorkingLabel(title: "Checking mailbox")
        }
      }
      if let problem { Text(problem).foregroundStyle(Ink.warning) }
      if submitted == query && !busy && results.isEmpty && problem == nil {
        Text("No matching messages").foregroundStyle(Ink.secondary)
      }
      if submitted == query {
        ForEach(results) { item in
          NavigationLink {
            ItemPage(item: item) { update in
              if let update {
                results = results.map { $0.id == item.id ? update : $0 }
              } else {
                results.removeAll { $0.id == item.id }
              }
            }
          } label: {
            RecentMailRow(item: item)
          }
        }
        if more { Button("Earlier messages") { Task { await search(next: true) } }.disabled(busy) }
      }
    }.scrollContentBackground(.hidden).readingPage().navigationTitle("Search mailbox")
      .task {
        guard let c = session.connection, providers.isEmpty else { return }
        do {
          providers = try await c.fetch("mail/accounts")
          if providers.isEmpty { problem = "No mail accounts are configured on this server." }
          if providers.count == 1 { provider = providers[0].id }
        } catch { problem = error.localizedDescription }
      }
      .task(id: provider) {
        guard let c = session.connection, !provider.isEmpty else { return }
        busy = true
        defer { busy = false }
        problem = nil
        folders = []
        folder = ""
        submitted = nil
        do {
          folders = try await c.mailbox("folders", params: ["provider": provider])
          folder = folders.first { $0.uppercased() == "INBOX" } ?? ""
        } catch { problem = error.localizedDescription }
      }.onChange(of: folder) { submitted = nil }
  }

  private func search(next: Bool = false) async {
    guard !busy, !folder.isEmpty, let c = session.connection else { return }
    busy = true
    defer { busy = false }
    problem = nil
    if !next {
      results = []
      submitted = nil
      before = nil
      more = false
    }
    do {
      var body = ["provider": provider, "folder": folder, "text": query]
      body["before"] = before
      let found: [Item] = try await c.mailbox("search", body: body)
      guard c == session.connection else { return }
      var ids = Set(results.map(\.id))
      results += found.filter { ids.insert($0.id).inserted }
      submitted = query
      more = found.count == 30
      before = found.last?.id
    } catch { problem = error.localizedDescription }
  }
}

struct MailControls: View {
  let item: Item
  let onUpdate: ((Item?) -> Void)?
  @Environment(Session.self) private var session
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.dismiss) private var dismiss
  @State private var updated: Item?
  @State private var problem: String?
  @State private var busy = false
  @State private var confirmTrash = false
  @State private var listAction = false
  @State private var moving = false
  @State private var folders: [String] = []
  @State private var thread: [Item]?
  @State private var files: [MailFile]?
  @State private var preview: FilePreview?
  @State private var picture: UIImage?
  private var meta: Item.Meta? { (updated ?? item).meta }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let moved = meta?.movedTo {
        Text("Moved to " + moved)
        if meta?.blocked == true {
          Button("Unblock sender") { action("unblock") }.disabled(busy)
        }
      } else {
        let layout = size >= .xxLarge
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: Measure.gap))
          : AnyLayout(HStackLayout(spacing: Measure.gap))
        layout {
          Menu("Mailbox", systemImage: "envelope") {
            Button(meta?.seen == true ? "Mark unread" : "Mark read") {
              action(meta?.seen == true ? "unread" : "read")
            }
            Button(meta?.flagged == true ? "Unflag" : "Flag") {
              action(meta?.flagged == true ? "unflag" : "flag")
            }
            Button("Move to folder…") {
              perform { c in
                folders = try await c.mailbox("folders", params: ["provider": meta?.provider ?? ""])
                moving = true
              }
            }
            if meta?.blocked == true {
              Button("Unblock sender") { action("unblock") }
            } else if meta?.folder?.uppercased() == "INBOX" {
              Button("Sender options…") { listAction = true }
            }
            Button("Archive") { action("archive") }
            Button("Move to Bin", role: .destructive) { confirmTrash = true }
          }
          Button("Thread") { perform { c in thread = try await c.mailbox(item.id + "/thread") } }
            .disabled(meta?.messageID == nil)
          Button("Files") { perform { c in files = try await c.mailbox(item.id + "/files") } }
        }.buttonStyle(.glass).disabled(busy)
        if busy { WorkingLabel(title: "Checking mailbox") }
        if meta?.unsubscribeRequested == true { Text("Unsubscribe requested.") }
        if let files {
          if files.isEmpty { Text("No attached files").foregroundStyle(Ink.secondary) }
          ForEach(files) { file in
            Button(file.name, systemImage: "paperclip") {
              preview = nil
              picture = nil
              perform { c in
                let result: FilePreview = try await c.mailbox(item.id + "/files/\(file.part)")
                if let encoded = result.image {
                  picture = try await Task.detached {
                    guard let bytes = Data(base64Encoded: encoded),
                      let image = UIImage(data: bytes),
                      let ready = image.preparingForDisplay()
                    else { throw Failure("The image could not be displayed.") }
                    return ready
                  }.value
                }
                preview = result
              }
            }.disabled(busy)
          }
        }
        if let preview {
          if let picture {
            Image(uiImage: picture).resizable().scaledToFit()
          } else if let text = preview.text {
            SelectablePassage(AttributedString(text))
            if preview.truncated == true { Text("Preview truncated").foregroundStyle(Ink.warning) }
          } else {
            Text("No preview for this type of file.")
          }
        }
        if let thread {
          if !thread.contains(where: { $0.id != item.id }) {
            Text("No other messages in this thread").foregroundStyle(Ink.secondary)
          }
          ForEach(thread) { entry in
            if entry.id != item.id {
              NavigationLink {
                ItemPage(item: entry)
              } label: {
                ReadingRow(
                  title: entry.meta?.address ?? entry.title, preview: entry.displayPreview,
                  detail: LibraryGroup.date(entry.date)?.formatted(date: .abbreviated, time: .shortened))
              }
            }
          }
        }
      }
      if let problem { Text(problem).foregroundStyle(Ink.warning) }
    }.font(TypeStyle.detail)
      .confirmationDialog("Move this message to Bin?", isPresented: $confirmTrash) {
        Button("Move to Bin", role: .destructive) { action("trash") }
      }
      .confirmationDialog("Sender options", isPresented: $listAction, titleVisibility: .visible) {
        Button("Block sender and move to Bin", role: .destructive) { action("block") }
        Button("Unsubscribe from list", role: .destructive) { action("unsubscribe") }
      } message: {
        Text("Blocking moves future mail from this address to Bin while the assistant is running.")
      }
      .confirmationDialog("Move to folder", isPresented: $moving) {
        ForEach(folders.filter { $0 != meta?.folder }, id: \.self) { name in
          Button(name) { action("move", to: name) }
        }
      }
  }

  private func perform(_ work: @escaping @MainActor (Connection) async throws -> Void) {
    guard !busy, let c = session.connection else { return }
    busy = true
    problem = nil
    Task {
      defer { busy = false }
      do { try await work(c) } catch { problem = error.localizedDescription }
    }
  }

  private func action(_ name: String, to folder: String? = nil) {
    perform { c in
      var body = ["action": name]
      body["destination"] = folder
      let result: Item = try await c.mailbox(item.id + "/action", body: body)
      guard c == session.connection else { return }
      updated = result
      if result.meta?.movedTo != nil && result.meta?.blocked != true {
        onUpdate?(nil)
        dismiss()
      } else {
        onUpdate?(result)
      }
    }
  }
}

struct MailboxReply: View {
  let item: Item
  let edited: String
  let finished: () -> Void
  @Environment(Session.self) private var session
  @State private var adding = false
  @State private var files: [String: Data] = [:]
  @State private var all = true
  @State private var picked: Set<Int> = []
  @State private var review: ReplyReview?
  @State private var problem: String?
  @State private var busy = false
  @State private var saved: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if let saved {
        Text("Saved in " + saved + ". Open your mail app to send it.")
        Button("Done") { finished() }
      } else {
        Picker("Recipients", selection: $all) {
          Text("Reply").tag(false)
          Text("Reply all").tag(true)
        }.pickerStyle(.segmented).onChange(of: all) { review = nil }
        if let review {
          LabeledContent("From", value: review.sender)
          LabeledContent("To", value: review.to)
          if !review.cc.isEmpty { LabeledContent("Cc", value: review.cc) }
          Text(review.subject).font(.headline)
          SelectablePassage(AttributedString(review.body))
          ForEach(review.files) { file in
            Toggle(
              file.name,
              isOn: Binding(
                get: { picked.contains(file.part) },
                set: { on in
                  if on { picked.insert(file.part) } else { picked.remove(file.part) }
                  self.review = nil
                }))
          }
        }
        ForEach(files.keys.sorted(), id: \.self) { name in
          Button("Remove " + name, systemImage: "minus.circle", role: .destructive) {
            files.removeValue(forKey: name)
            review = nil
          }
        }
        Button("Attach from Files", systemImage: "paperclip") { adding = true }
          .fileImporter(isPresented: $adding, allowedContentTypes: [.data]) { selection in
            do {
              let url = try selection.get()
              let room = 10 * 1024 * 1024 - files.values.reduce(0) { $0 + $1.count }
              guard files[url.lastPathComponent] == nil else {
                throw Failure("Remove the file with this name before replacing it.")
              }
              busy = true
              Task {
                defer { busy = false }
                do {
                  let data = try await Task.detached {
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    guard let data = try handle.read(upToCount: room + 1), !data.isEmpty,
                      data.count <= room
                    else { throw Failure("Choose a nonempty file. Total limit is 10 MiB.") }
                    return data
                  }.value
                  files[url.lastPathComponent] = data
                  review = nil
                  problem = nil
                } catch { problem = error.localizedDescription }
              }
            } catch { problem = error.localizedDescription }
          }
        if !picked.isEmpty { Text("\(picked.count) attachment(s) selected") }
        Button(review == nil ? "Review threaded reply" : "Save to account Drafts") {
          Task { await submit() }
        }.buttonStyle(.glass)
        if busy { WorkingLabel(title: "Checking mailbox") }
        if let problem { Text(problem).foregroundStyle(Ink.warning) }
        Text("Bok never sends this reply. Open Drafts in your mail app to send it.")
          .foregroundStyle(Ink.secondary)
      }
    }.font(TypeStyle.detail).disabled(busy)
      .onChange(of: edited) { review = nil }
  }

  private func submit() async {
    guard !busy, let c = session.connection else { return }
    busy = true
    defer { busy = false }
    problem = nil
    var body: [String: Any] = ["reply_all": all, "files": picked.sorted()]
    let snapshot = files
    body["uploads"] = await Task.detached {
      snapshot.keys.sorted().map { ["name": $0, "data": snapshot[$0]!.base64EncodedString()] }
    }.value
    do {
      if let review {
        body["confirmation"] = review.confirmation
        let result: MailSave = try await c.mailbox(item.id + "/reply", body: body)
        guard c == session.connection, result.saved else { return }
        saved = result.folder
        ItemReminder.remove(draft: item.id)
        session.drafts.removeAll { $0.id == item.id }
      } else {
        review = try await c.mailbox(item.id + "/reply", body: body)
      }
    } catch {
      review = nil
      problem = error.localizedDescription
    }
  }
}
