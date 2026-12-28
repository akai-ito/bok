import SwiftUI

private struct MessageChat: Decodable, Identifiable, Sendable {
  let id, title, date, body: String
  let group: Bool
  let sources: [String]
  let speaker: String?
}

struct MessageConversations: View {
  @Environment(Session.self) private var session
  @State private var source = ""
  @State private var query = ""
  @State private var chats: [MessageChat] = []
  @State private var loaded: String?
  @State private var issue: String?
  @State private var request = UUID()
  private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    VStack(spacing: 0) {
      if session.connection != nil {
        ScopeStrip(values: [("", "All"), ("WhatsApp", "WhatsApp"), ("Telegram", "Telegram")],
                   selection: $source)
          .padding(.leading, Measure.content).padding(.vertical, Measure.gap)
        if term.isEmpty {
          directory
            .task(id: source) { if loaded != source { await load() } }
            .refreshable { await load() }
        } else {
          MessageHistory(source: source, query: term).id(source + "/" + term)
        }
      } else {
        ContentUnavailableView {
          Label("Connect to see messages", systemImage: "bubble.left.and.bubble.right")
        } actions: {
          NavigationLink("Settings") { SettingsView().navigationTitle("Settings") }
        }
      }
    }
    .searchable(text: $query, prompt: "Search messages, people and groups")
    .scrollDismissesKeyboard(.interactively)
  }

  private var directory: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        if loaded != source {
          ProgressView().accessibilityLabel("Loading conversations").padding(Measure.gutter)
        } else if let issue {
          Text(issue).font(TypeStyle.detail).foregroundStyle(Ink.warning)
          Button("Try again") { Task { await load() } }.frame(minHeight: Measure.hit)
        } else if chats.isEmpty {
          ContentUnavailableView("No conversations yet", systemImage: "bubble.left.and.bubble.right")
        } else {
          ForEach(chats) { chat in
            NavigationLink {
              MessageHistory(chat: chat).navigationTitle(chat.title)
            } label: {
              ConversationPreview(chat: chat, showSource: source.isEmpty)
            }.buttonStyle(.plain)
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
      if !size.isAccessibilitySize {
        let tint = chat.group ? Ink.Data.strength : Ink.Data.water
        Group {
          if chat.group {
            Image(systemName: "person.2.fill").glyph(18)
          } else if let first = chat.title.first, first.isLetter {
            Text(String(first).uppercased()).font(.system(.title3, design: .serif))
          } else {
            Image(systemName: "person.fill").glyph(17)
          }
        }.foregroundStyle(tint).frame(width: Measure.hit, height: Measure.hit)
          .background(tint.opacity(0.12), in: Circle()).accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: Measure.tight) {
        HStack(alignment: .firstTextBaseline) {
          Text(verbatim: chat.title).font(TypeStyle.label).lineLimit(2)
          Spacer(minLength: Measure.gap)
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
      }
    }.multilineTextAlignment(.leading).padding(.vertical, Measure.inset)
      .contentShape(Rectangle()).accessibilityElement(children: .combine)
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
        group: item.meta?.group == true, sources: [item.source], speaker: item.meta?.speaker)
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
  @Environment(Session.self) private var session
  @State private var rows: [Item] = []
  @State private var more = false
  @State private var busy = false
  @State private var issue: String?
  @State private var offset = 0
  private let limit = 40

  @State private var details: Item?
  @State private var position = ScrollPosition(edge: .bottom)

  var body: some View {
    Group {
      if let chat, !rows.isEmpty {
        timeline(chat)
      } else {
        ScrollView {
          LazyVStack(spacing: Measure.inset) {
            ForEach(rows) { row in
              NavigationLink { MessageMatch(item: row) } label: { LibraryRow(item: row, query: query) }
                .buttonStyle(.plain)
            }
            status
          }.padding(.horizontal, Measure.gutter)
        }
      }
    }
    .background(Ink.canvas)
    .task { if rows.isEmpty { await load() } }
    .refreshable { await load() }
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

  private func timeline(_ chat: MessageChat) -> some View {
    ScrollView {
      status
      // The API pages backwards. Keep the oldest visible ID anchored as we prepend a page.
      LazyVStack(spacing: Measure.tight) {
        ForEach(rows.enumerated().reversed(), id: \.element.id) { index, row in
          MessageLine(
            item: row, previous: index + 1 < rows.count ? rows[index + 1] : nil,
            next: index > 0 ? rows[index - 1] : nil, chat: chat,
            showDetails: { details = row })
            .id(row.id)
        }
      }.scrollTargetLayout()
        .padding(.horizontal, Measure.content).padding(.bottom, Measure.gutter)
    }
    .defaultScrollAnchor(.bottom)
    .scrollPosition($position)
    .onChange(of: rows.last?.id) { prior, _ in
      if let prior, rows.contains(where: { $0.id == prior }) {
        position.scrollTo(id: prior, anchor: .top)
      }
    }
    .toolbar {
      if !chat.group, let meta = rows.first?.meta, meta.self_chat != true {
        ToolbarItem(placement: .principal) {
          PersonLink(label: chat.title, address: nil, phone: meta.conversation_phone, confirmName: true)
            .labelStyle(.titleOnly).font(TypeStyle.headline).tint(Ink.primary)
        }
      }
    }
  }

  @ViewBuilder private var status: some View {
    if busy {
      ProgressView().accessibilityLabel(chat == nil ? "Searching messages" : "Loading messages")
        .frame(minHeight: Measure.hit)
    } else if let issue {
      Text(issue).font(TypeStyle.detail).foregroundStyle(Ink.warning)
      Button("Try again") { Task { await load(older: !rows.isEmpty) } }.frame(minHeight: Measure.hit)
    } else if more {
      Button(chat == nil ? "Show more" : "Earlier messages") {
        Task { await load(older: true) }
      }.font(TypeStyle.detail).frame(minHeight: Measure.hit)
    } else if rows.isEmpty {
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
  let showDetails: () -> Void
  @Environment(Session.self) private var session
  @Environment(\.dynamicTypeSize) private var size
  private var mine: Bool { item.meta?.outgoing == true || item.meta?.self_chat == true }
  private var sender: String {
    if mine { return "You" }
    return item.meta?.speaker ?? item.meta?.sender_phone ?? (chat.group ? "Unknown sender" : chat.title)
  }

  private func sameRun(_ other: Item?, _ time: Date?) -> Bool {
    guard let other, other.source == item.source, let time,
      let then = LibraryGroup.date(other.date), Calendar.current.isDate(time, inSameDayAs: then),
      abs(time.timeIntervalSince(then)) < 180,
      mine == (other.meta?.outgoing == true || other.meta?.self_chat == true)
    else { return false }
    if mine || !chat.group { return true }
    guard let id = item.meta?.sender_phone ?? item.meta?.speaker else { return false }
    return id == (other.meta?.sender_phone ?? other.meta?.speaker)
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
          .padding(.vertical, Measure.inset).accessibilityAddTraits(.isHeader)
      }
      VStack(alignment: mine ? .trailing : .leading, spacing: Measure.tight) {
        if first && chat.group && !mine {
          if item.meta?.speaker != nil || item.meta?.sender_phone != nil {
            PersonLink(label: sender, address: nil, phone: item.meta?.sender_phone, confirmName: true)
              .labelStyle(.titleOnly).font(TypeStyle.filter).tint(Ink.Data.water)
          } else {
            Text("Unknown sender").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          }
        }
        Menu {
          Button { UIPasteboard.general.string = item.body } label: {
            Label("Copy", systemImage: "doc.on.doc")
          }
          Button { session.ask(about: item) } label: {
            Label("Attach in Bok", systemImage: "paperclip")
          }
          Button(action: showDetails) {
            Label("Message details", systemImage: "info.circle")
          }
        } label: {
          bubble
        }.buttonStyle(.plain)
          .accessibilityLabel(Text(verbatim: sender + ", " + item.body))
          .accessibilityHint("Copy, attach or view details")
        if !sameRun(next, time) {
          HStack(spacing: Measure.tight) {
            if let time { Text(time, style: .time) }
            Text(verbatim: item.source)
          }.font(.caption).foregroundStyle(Ink.secondary).padding(.bottom, Measure.gap)
        }
      }
      .padding(mine ? .leading : .trailing, size.isAccessibilitySize ? 0 : Measure.hit)
      .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
  }

  private var bubble: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      if let quote = item.meta?.quote, !quote.isEmpty {
        Text(verbatim: quote).font(TypeStyle.detail).lineLimit(3).foregroundStyle(Ink.secondary)
          .padding(.leading, Measure.gap)
          .overlay(alignment: .leading) { Capsule().fill(Ink.secondary).frame(width: 2) }
      }
      if let file = item.meta?.media, let name = file.name {
        Label(name, systemImage: file.mime?.hasPrefix("image/") == true ? "photo" : "paperclip")
          .font(TypeStyle.detail).foregroundStyle(Ink.passage)
        let suffix = "[" + name + "]"
        let caption = item.body.hasSuffix(suffix)
          ? String(item.body.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
          : item.body
        if !caption.isEmpty { Text(verbatim: caption) }
      } else {
        Text(verbatim: item.body)
      }
    }.font(TypeStyle.body).foregroundStyle(Ink.primary).multilineTextAlignment(.leading)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.vertical, Measure.gap).padding(.horizontal, Measure.inset)
      .frame(minWidth: Measure.hit, minHeight: Measure.hit)
      .background(mine ? Ink.Data.water.opacity(0.19) : Ink.underlay,
                  in: .rect(cornerRadius: Measure.gutter))
      .contentShape(Rectangle())
  }
}
