import SwiftUI

private struct MessageChat: Decodable, Identifiable, Sendable {
  let id, title, date, body: String
  let group: Bool
  let sources: [String]
  let speaker: String?
  var phone: String?
  var aliases: [String]?
  var selfChat: Bool?
  var unread: Int?

  func matches(_ term: String) -> Bool {
    ([title, phone ?? ""] + (aliases ?? [])).contains { $0.localizedStandardContains(term) }
  }
}

struct MessageConversations: View {
  @Environment(Session.self) private var session
  @State private var filter = ""
  private var onlyUnread: Bool { filter == "unread" }
  private var source: String { onlyUnread ? "" : filter }
  @State private var query = ""
  @State private var chats: [MessageChat] = []
  @State private var loaded: String?
  @State private var issue: String?
  @State private var request = UUID()
  private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    VStack(spacing: 0) {
      if session.connection != nil {
        ScopeStrip(values: [("", "All"), ("unread", "Unread"), ("WhatsApp", "WhatsApp"), ("Telegram", "Telegram")],
                   selection: $filter)
          .padding(.leading, Measure.content).padding(.vertical, Measure.gap)
        if term.isEmpty || onlyUnread {
          directory
            .refreshable { await load() }
        } else {
          let matches = loaded == source && issue == nil ? chats.filter { $0.matches(term) } : []
          MessageHistory(source: source, query: term, matches: matches).id(source + "/" + term)
        }
      } else {
        ContentUnavailableView {
          Label("Connect to see messages", systemImage: "bubble.left.and.bubble.right")
        } actions: {
          NavigationLink("Settings") { SettingsView().navigationTitle("Settings") }
        }
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if session.connection != nil {
        HStack(spacing: Measure.gap) {
          Image(systemName: "magnifyingglass").foregroundStyle(Ink.secondary)
          TextField(onlyUnread ? "Search unread chats" : "Search messages, people and groups", text: $query)
            .autocorrectionDisabled().submitLabel(.search)
          if !query.isEmpty {
            Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
              .labelStyle(.iconOnly).frame(width: Measure.hit, height: Measure.hit)
          }
        }
        .padding(.leading, Measure.content).padding(.trailing, Measure.tight)
        .frame(minHeight: Measure.hit).glass(Measure.cardRadius)
        .padding(.horizontal, Measure.content).padding(.vertical, Measure.gap)
      }
    }
    .scrollDismissesKeyboard(.interactively)
    .task(id: source) { await load() }
  }

  private var directory: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        if loaded != source {
          LoadingRows("Loading conversations", count: 4)
        } else if let issue {
          Text(issue).font(TypeStyle.detail).foregroundStyle(Ink.warning)
          Button("Try again") { Task { await load() } }.frame(minHeight: Measure.hit)
        } else if chats.isEmpty {
          ContentUnavailableView("No conversations yet", systemImage: "bubble.left.and.bubble.right")
        } else {
          let unread = chats.filter { $0.unread != nil && (term.isEmpty || $0.matches(term)) }
          if onlyUnread {
            Text("Only chats reported unread by the source appear here. WhatsApp counts can be incomplete. Opening a chat in Bok leaves it unread.")
              .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
              .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, Measure.inset)
            if unread.isEmpty {
              ContentUnavailableView(term.isEmpty ? "No confirmed unread chats" : "No matching unread chats",
                                     systemImage: "bubble.left")
            }
          }
          ForEach(unread) { chat in
            ConversationPreview(chat: chat, showSource: source.isEmpty)
          }
          if !onlyUnread {
            ForEach(chats.filter { $0.unread == nil }) { chat in
              ConversationPreview(chat: chat, showSource: source.isEmpty)
            }
          }
        }
      }.padding(.horizontal, Measure.gutter)
    }
  }

  private func load() async {
    guard let connection = session.connection else { return }
    let token = UUID()
    request = token
    let selected = source
    do {
      let result: [MessageChat] = try await connection.fetch("conversations", params: ["source": selected])
      guard !Task.isCancelled, session.connection == connection, request == token else { return }
      chats = result
      loaded = selected
      issue = nil
    } catch {
      guard !Task.isCancelled, session.connection == connection, request == token else { return }
      loaded = selected
      issue = error.localizedDescription
    }
  }
}

private struct ConversationPreview: View {
  let chat: MessageChat
  let showSource: Bool
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    HStack(alignment: .top, spacing: Measure.inset) {
      if chat.group {
        NavigationLink {
          GroupPeople(id: chat.id, title: chat.title, source: chat.sources.first ?? "")
        } label: {
          ContactAvatar(title: chat.title, phone: nil, chat: chat.id, group: true)
        }.accessibilityLabel("Group details for " + chat.title)
          .buttonStyle(ReadingPress()).padding(.top, Measure.inset)
      } else if chat.selfChat != true {
        PersonLink(label: chat.title, address: nil, phone: chat.phone, avatarChat: chat.id)
          .buttonStyle(ReadingPress()).accessibilityLabel("Contact for " + chat.title)
          .padding(.top, Measure.inset)
      }
      NavigationLink {
        MessageHistory(chat: chat).navigationTitle(chat.title).navigationBarTitleDisplayMode(.inline)
      } label: {
        HStack(alignment: .top, spacing: Measure.inset) {
          if chat.selfChat == true {
            ContactAvatar(title: chat.title, phone: nil)
          }
          details
        }.frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, Measure.inset).contentShape(Rectangle())
      }.buttonStyle(ReadingPress())
    }
  }

  private var details: some View {
    VStack(alignment: .leading, spacing: Measure.tight) {
      HStack(alignment: .firstTextBaseline) {
        Text(verbatim: chat.title).font(TypeStyle.label).lineLimit(2)
        Spacer(minLength: Measure.gap)
        if let unread = chat.unread {
          if unread > 0 {
            Text(unread, format: .number).font(TypeStyle.caption.bold()).foregroundStyle(Ink.canvas)
              .padding(.horizontal, Measure.gap).padding(.vertical, Measure.tight)
              .background(Ink.danger, in: Capsule()).accessibilityLabel("\(unread) unread")
          } else {
            Circle().fill(Ink.danger).frame(width: Measure.gap, height: Measure.gap)
              .accessibilityLabel("Marked unread")
          }
        }
        if !size.isAccessibilitySize { timestamp }
      }
      let speaker = chat.group || chat.speaker == "You" ? chat.speaker : nil
      let prefix = speaker.map { $0 + ": " } ?? ""
      Text(verbatim: prefix + chat.body.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        .font(TypeStyle.detail).foregroundStyle(Ink.passage).lineLimit(2)
      if showSource || size.isAccessibilitySize {
        HStack {
          if showSource {
            Text(verbatim: chat.sources.joined(separator: " · "))
              .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          }
          if size.isAccessibilitySize { timestamp }
        }
      }
    }.multilineTextAlignment(.leading).accessibilityElement(children: .combine)
  }

  @ViewBuilder private var timestamp: some View {
    if let time = LibraryGroup.date(chat.date) {
      Group {
        if Calendar.current.isDateInToday(time) { Text(time, style: .time) }
        else if Calendar.current.isDateInYesterday(time) { Text("Yesterday") }
        else { Text(time, format: .dateTime.day().month(.abbreviated)) }
      }.font(TypeStyle.caption).foregroundStyle(Ink.secondary).fixedSize(horizontal: true, vertical: false)
    }
  }
}

struct MessageMatch: View {
  let item: Item
  @State private var latest = false

  var body: some View {
    if let id = item.meta?.chat {
      let chat = MessageChat(
        id: id, title: item.title, date: item.date, body: item.body,
        group: item.meta?.group == true, sources: [item.source], speaker: item.meta?.speaker,
        phone: item.meta?.conversation_phone)
      MessageHistory(chat: chat, match: latest ? nil : item)
        .id(latest).navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          if !latest {
            ToolbarItem(placement: .topBarTrailing) {
              Button { latest = true } label: {
                Label("Latest messages", systemImage: "arrow.down")
              }
            }
          }
        }
    } else {
      MessageContext(item: item).padding(Measure.gutter)
    }
  }
}

private struct MessageHistory: View {
  var chat: MessageChat? = nil
  var match: Item? = nil
  var source = ""
  var query = ""
  var matches: [MessageChat] = []
  @Environment(Session.self) private var session
  @State private var rows: [Item] = []
  @State private var allMatches = false
  @State private var more = false
  @State private var busy = false
  @State private var issue: String?
  @State private var offset = 0
  private let limit = 40

  @State private var details: Item?
  @State private var exploring: Item?
  @State private var discoveries = RelatedDiscoveries()
  @State private var discoveryPage = UUID()
  @State private var position = ScrollPosition(edge: .bottom)

  var body: some View {
    Group {
      if let chat, !rows.isEmpty {
        timeline(chat)
      } else {
        ScrollView {
          LazyVStack(spacing: Measure.inset) {
            if !matches.isEmpty {
              section("People and groups")
              ForEach(matches.prefix(allMatches ? matches.count : 5)) { match in
                ConversationPreview(chat: match, showSource: source.isEmpty)
              }
              if matches.count > 5 {
                Button(allMatches ? "Show fewer chats" : "Show all chats (\(matches.count))") {
                  allMatches.toggle()
                }.font(TypeStyle.detail).frame(minHeight: Measure.hit)
              }
              if busy || !rows.isEmpty { section("Messages") }
            }
            ForEach(rows) { row in
              NavigationLink { MessageMatch(item: row) } label: { LibraryRow(item: row, query: query) }
                .buttonStyle(ReadingPress())
            }
            status
          }.padding(.horizontal, Measure.gutter)
        }
      }
    }
    .readingPage()
    .task { if rows.isEmpty { await load() } }
    .refreshable { await load() }
    .sheet(item: $exploring) { message in
      ExploreMessage(item: message).presentationDetents([.medium, .large])
    }
    .sheet(item: $details) { item in
      NavigationStack {
        ScrollView { MessageContext(item: item).padding(Measure.gutter) }
          .background(Ink.canvas).navigationTitle(item.source)
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("Done") { details = nil }
            }
            ToolbarItem(placement: .bottomBar) {
              Button { details = nil; session.ask(about: item) } label: {
                Label("Attach in Bok", systemImage: "paperclip").labelStyle(.titleAndIcon)
              }
            }
          }
      }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
  }

  private func section(_ title: LocalizedStringKey) -> some View {
    Text(title).font(TypeStyle.filter).foregroundStyle(Ink.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.top, Measure.inset).accessibilityAddTraits(.isHeader)
  }

  private func timeline(_ chat: MessageChat) -> some View {
    // Resolve the row width from the visible screen before laying out lazy text views.
    GeometryReader { viewport in
      let lineWidth = max(0, viewport.size.width - 2 * Measure.content)
      ScrollView {
        status
        if discoveries.unavailable {
          Button("Retry discoveries", systemImage: "arrow.clockwise") {
            Task { await discoveries.load(rows.map(\.id), in: session) }
          }.font(TypeStyle.caption).frame(minHeight: Measure.hit)
        }
        // The API pages backwards. Keep the oldest visible ID anchored as we prepend a page.
        LazyVStack(spacing: Measure.tight) {
          ForEach(rows.enumerated().reversed(), id: \.element.id) { index, row in
            MessageLine(
              item: row, previous: index + 1 < rows.count ? rows[index + 1] : nil,
              next: index > 0 ? rows[index - 1] : nil, chat: chat, discoveries: discoveries,
              showDetails: { details = row }, explore: { exploring = row })
              .frame(width: lineWidth)
              .id(row.id)
          }
        }
        .scrollTargetLayout()
        .frame(width: viewport.size.width)
        .padding(.bottom, Measure.gutter)
      }
      .defaultScrollAnchor(.bottom)
      .task(id: discoveryPage) { await discoveries.load(rows.map(\.id), in: session) }
      .scrollPosition($position)
      .onChange(of: rows.last?.id) { prior, _ in
        if let prior, rows.contains(where: { $0.id == prior }) {
          position.scrollTo(id: prior, anchor: .top)
        }
      }
    }
    .toolbar {
      if chat.group {
        ToolbarItem(placement: .principal) {
          NavigationLink {
            GroupPeople(id: chat.id, title: chat.title, source: chat.sources.first ?? "")
          } label: {
            Label(chat.title, systemImage: "person.2").font(TypeStyle.headline).lineLimit(1)
          }.accessibilityHint("Open group details")
        }
      } else if let meta = rows.first?.meta, meta.self_chat != true {
        ToolbarItem(placement: .principal) {
          PersonLink(label: chat.title, address: nil,
                     phone: chat.phone ?? rows.lazy.compactMap { $0.meta?.conversation_phone }.first
                       ?? rows.lazy.compactMap { $0.meta?.sender_phone }.first)
            .accessibilityIdentifier("Conversation contact")
            .labelStyle(.titleOnly).font(TypeStyle.headline).tint(Ink.primary)
        }
      }
    }
  }

  @ViewBuilder private var status: some View {
    if busy {
      WorkingLabel(title: chat == nil ? "Searching messages" : "Loading messages")
        .frame(minHeight: Measure.hit)
    } else if let issue {
      Text(issue).font(TypeStyle.detail).foregroundStyle(Ink.warning)
      Button("Try again") { Task { await load(older: !rows.isEmpty) } }.frame(minHeight: Measure.hit)
    } else if more {
      Button(chat == nil ? "Show more" : "Earlier messages") {
        Task { await load(older: true) }
      }.font(TypeStyle.detail).frame(minHeight: Measure.hit)
    } else if rows.isEmpty && matches.isEmpty {
      ContentUnavailableView(chat == nil ? "No matches" : "No synced messages", systemImage: "bubble.left")
    }
  }

  private func load(older: Bool = false) async {
    guard !busy, let connection = session.connection else { return }
    busy = true
    defer { busy = false }
    var params = ["limit": String(limit)]
    let path: String
    if let chat {
      path = "conversations/" + chat.id
      params["before"] = older ? rows.last?.id : match?.id
    } else {
      path = "conversations/search"
      params["source"] = source
      params["q"] = query
      params["offset"] = String(older ? offset : 0)
    }
    do {
      if chat == nil && !older { try await Task.sleep(for: .milliseconds(170)) }
      let result: [Item] = try await connection.fetch(path, params: params)
      guard !Task.isCancelled, session.connection == connection else { return }
      if !older { rows = match.map { [$0] } ?? []; offset = 0 }
      var seen = Set(rows.map(\.id))
      rows.append(contentsOf: result.filter { seen.insert($0.id).inserted })
      offset += result.count
      more = result.count == limit
      if chat != nil {
        if !older { discoveries = RelatedDiscoveries() }
        discoveryPage = UUID()
      }
      issue = nil
    } catch {
      guard !Task.isCancelled, session.connection == connection else { return }
      issue = error.localizedDescription
    }
  }
}

private struct MessageLine: View {
  let item: Item
  let previous, next: Item?
  let chat: MessageChat
  let discoveries: RelatedDiscoveries
  let showDetails, explore: () -> Void
  @State private var actionSheet = false
  @Environment(Session.self) private var session
  @Environment(\.dynamicTypeSize) private var size
  private var mine: Bool { item.meta?.outgoing == true || item.meta?.self_chat == true }
  private var sender: String {
    if mine { return "You" }
    return item.meta?.contact_name ?? item.meta?.speaker ?? item.meta?.sender_phone
      ?? (chat.group ? "Unknown sender" : chat.title)
  }

  private func sameRun(_ other: Item?, _ time: Date?) -> Bool {
    guard let other, other.source == item.source, let time,
      let then = LibraryGroup.date(other.date), Calendar.current.isDate(time, inSameDayAs: then),
      abs(time.timeIntervalSince(then)) < 180,
      mine == (other.meta?.outgoing == true || other.meta?.self_chat == true)
    else { return false }
    if mine || !chat.group { return true }
    guard let id = item.meta?.participant ?? item.meta?.sender_phone else { return false }
    return id == (other.meta?.participant ?? other.meta?.sender_phone)
  }

  var body: some View {
    let time = LibraryGroup.date(item.date)
    let first = !sameRun(previous, time)
    VStack(spacing: Measure.tight) {
      if let time, previous.flatMap({ LibraryGroup.date($0.date) }).map({
        !Calendar.current.isDate($0, inSameDayAs: time)
      }) ?? true {
        Text(time.formatted(.dateTime.day().month(.wide).weekday(.abbreviated).year()))
          .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          .padding(.horizontal, Measure.inset).padding(.vertical, Measure.gap)
          .background(Ink.surface, in: Capsule())
          .padding(.vertical, Measure.inset).accessibilityAddTraits(.isHeader)
      }
      VStack(alignment: mine ? .trailing : .leading, spacing: Measure.tight) {
        if first && chat.group && !mine {
          if item.meta?.speaker != nil || item.meta?.sender_phone != nil || item.meta?.contact_name != nil {
            PersonLink(label: sender, address: nil, phone: item.meta?.sender_phone, avatar: true)
              .labelStyle(.titleOnly).font(TypeStyle.filter).tint(Ink.Data.water)
              .accessibilityIdentifier("Message sender")
            if let alias = item.meta?.speaker, alias != sender {
              Text(verbatim: alias).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            }
          } else {
            Text("Unknown sender").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          }
        }
        let content = MailText.linked(caption)
        if content.runs.contains(where: { $0.link != nil }) || downloadedImage {
          bubble(content, interactive: true)
        } else {
          bubble(content, interactive: false)
            .onTapGesture { actionSheet = true }
            .confirmationDialog("Message actions", isPresented: $actionSheet) { actions }
            .accessibilityActions { actions }
            .accessibilityHint("Tap for message actions. Touch and hold to select text.")
        }
        DiscoveryCues(index: discoveries, origin: item.id)
        if !sameRun(next, time) {
          HStack(spacing: Measure.tight) {
            if let time { Text(time, style: .time) }
            Text(verbatim: item.source)
          }.font(.caption).foregroundStyle(Ink.secondary).padding(.bottom, Measure.gap)
        }
      }
      .padding(mine ? .leading : .trailing, size.isAccessibilitySize ? 0 : Measure.hit)
      .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }.frame(maxWidth: .infinity)
  }

  @ViewBuilder private var actions: some View {
    Button { UIPasteboard.general.string = item.body } label: {
      Label("Copy", systemImage: "doc.on.doc")
    }
    Button { session.ask(about: item) } label: {
      Label("Attach in Bok", systemImage: "paperclip")
    }
    Button(action: explore) { Label("Explore a phrase…", systemImage: "text.magnifyingglass") }
    Button(action: showDetails) { Label("Message details", systemImage: "info.circle") }
  }

  private var downloadedImage: Bool {
    item.meta?.media?.mime?.hasPrefix("image/") == true && item.meta?.media?.status == nil
  }

  private var caption: String {
    guard let name = item.meta?.media?.name else { return item.body }
    // A downloaded file can gain an extension after the provider supplied its caption.
    let placeholders = ["[" + name + "]", "[" + (name as NSString).deletingPathExtension + "]"]
    guard let suffix = placeholders.first(where: {
      item.body == $0 || item.body.hasSuffix("\n" + $0)
    }) else { return item.body }
    return String(item.body.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func bubble(_ content: AttributedString, interactive: Bool) -> some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      if let quote = item.meta?.quote, !quote.isEmpty {
        Text(verbatim: quote).font(TypeStyle.detail).lineLimit(3).foregroundStyle(Ink.secondary)
          .padding(.leading, Measure.gap)
          .overlay(alignment: .leading) { Capsule().fill(Ink.secondary).frame(width: 2) }
      }
      if downloadedImage {
        ConversationPicture(message: item.id)
          .overlay(alignment: .topTrailing) {
            if content.characters.isEmpty {
              Menu { actions } label: {
                Label("Message actions", systemImage: "ellipsis").labelStyle(.iconOnly)
                  .frame(width: Measure.hit, height: Measure.hit).background(.regularMaterial, in: Circle())
              }.padding(Measure.tight)
            }
          }
      } else if let file = item.meta?.media {
        if file.mime?.hasPrefix("image/") == true {
          Label("Photo unavailable", systemImage: "photo")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        } else if let name = file.name {
          Label(name, systemImage: "paperclip").font(TypeStyle.detail).foregroundStyle(Ink.passage)
        }
      }
      HStack(alignment: .bottom, spacing: Measure.tight) {
        if !content.characters.isEmpty {
          SelectablePassage(
            content, color: Ink.primary, spacing: 1,
            onTap: interactive ? nil : { actionSheet = true })
        }
        if interactive && !content.characters.isEmpty {
          Menu { actions } label: {
            Label("Message actions", systemImage: "ellipsis")
              .labelStyle(.iconOnly).foregroundStyle(Ink.secondary)
              .frame(width: Measure.hit, height: Measure.hit)
          }
        }
      }
    }.font(TypeStyle.body).foregroundStyle(Ink.primary).multilineTextAlignment(.leading)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.vertical, Measure.gap).padding(.horizontal, Measure.inset)
      .frame(minWidth: Measure.hit, minHeight: Measure.hit)
      .background(mine ? Ink.Data.water.opacity(0.19) : Ink.surface,
                  in: UnevenRoundedRectangle(
                    topLeadingRadius: Measure.gutter, bottomLeadingRadius: mine ? Measure.gutter : Measure.gap,
                    bottomTrailingRadius: mine ? Measure.gap : Measure.gutter, topTrailingRadius: Measure.gutter))
      .contentShape(Rectangle())
  }
}

private struct ConversationPicture: View {
  let message: String
  @Environment(Session.self) private var session
  @State private var image: UIImage?
  @State private var failed = false
  @State private var expanded = false

  var body: some View {
    Color.clear.aspectRatio(4 / 3, contentMode: .fit).frame(maxWidth: 240)
      .background(Ink.canvas.opacity(0.45))
      .overlay {
        if let image {
          Button { expanded = true } label: {
            Image(uiImage: image).resizable().scaledToFill()
          }.buttonStyle(.plain).accessibilityLabel("View photo")
        } else if failed {
          Label("Photo unavailable", systemImage: "photo")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        } else {
          LoadingMark().accessibilityLabel("Loading photo")
        }
      }
      .clipShape(.rect(cornerRadius: Measure.inset))
      .contentShape(Rectangle())
      .task(id: message) {
        guard let connection = session.connection else { failed = true; return }
        failed = false
        let result = try? await connection.chatImage("messages/" + message + "/image")
        guard !Task.isCancelled, connection == session.connection else { return }
        image = result
        failed = result == nil
      }
      .sheet(isPresented: $expanded) {
        NavigationStack {
          if let image {
            Image(uiImage: image).resizable().scaledToFit()
              .frame(maxWidth: .infinity, maxHeight: .infinity).background(Ink.canvas)
              .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                  Button("Done") { expanded = false }
                }
              }
          }
        }
      }
  }
}

/// A phrase can be chosen without retyping it. The question stays editable in the composer.
private struct ExploreMessage: View {
  let item: Item
  @Environment(Session.self) private var session
  @Environment(\.dismiss) private var dismiss
  @State private var topic = ""

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: Measure.inset) {
        Text("Select a word or phrase, or enter one below.")
          .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        TopicSelection(text: item.body, topic: $topic)
        TextField("Topic (optional)", text: $topic).textFieldStyle(.roundedBorder)
        Button("Prepare question") {
          let subject = topic.trimmingCharacters(in: .whitespacesAndNewlines)
          let focus = subject.isEmpty ? "the subject of this message" : "“" + subject + "”"
          let question = "Explain " + focus + " in context. Give me the key facts and sources."
          dismiss()
          session.ask(about: item)
          let existing = session.input
          session.input = existing.isEmpty ? question : existing + "\n\n" + question
        }.buttonStyle(.glassProminent).frame(maxWidth: .infinity)
      }.padding(Measure.gutter)
        .navigationTitle("Explore").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
          }
        }
    }
  }
}

private struct TopicSelection: UIViewRepresentable {
  let text: String
  @Binding var topic: String

  final class Selection: NSObject, UITextViewDelegate {
    @Binding var topic: String
    init(_ binding: Binding<String>) { _topic = binding }

    func textViewDidChangeSelection(_ textView: UITextView) {
      if let range = textView.selectedTextRange, !range.isEmpty, let value = textView.text(in: range) {
        topic = value
      }
    }
  }

  func makeCoordinator() -> Selection { Selection($topic) }

  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.isEditable = false
    view.isSelectable = true
    view.backgroundColor = .clear
    view.font = .preferredFont(forTextStyle: .body)
    view.adjustsFontForContentSizeCategory = true
    view.text = text
    view.delegate = context.coordinator
    return view
  }

  func updateUIView(_ view: UITextView, context: Context) {}
}
