import ParallaxLogic
import SwiftUI

struct ChatSection: View {
  let group: LibraryGroup
  @AppStorage private var collapsed: Bool
  @Environment(\.reducedMotion) private var reduce

  let archived: Bool
  let compact: Bool
  let changed: () -> Void

  init(group: LibraryGroup, archived: Bool = false, compact: Bool = true,
       changed: @escaping () -> Void = {}) {
    self.group = group
    self.archived = archived
    self.compact = compact
    self.changed = changed
    let scope = compact ? "sidebar" : (archived ? "archived" : "active")
    _collapsed = AppStorage(wrappedValue: false, "bok.collapsedChats." + scope + "." + group.title)
  }

  var body: some View {
    Button {
      withAnimation(Rhythm.change(reduce)) { collapsed.toggle() }
    } label: {
      HStack(spacing: Measure.gap) {
        Text(group.title).font(TypeStyle.filter)
        if collapsed {
          Text(group.items.count, format: .number).font(TypeStyle.caption)
          ChatIndicators(items: group.items)
        }
        Spacer()
        Image(systemName: "chevron.right").glyph(11)
          .rotationEffect(.degrees(collapsed ? 0 : 90)).accessibilityHidden(true)
      }.foregroundStyle(Ink.secondary).frame(minHeight: Measure.hit).contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityAddTraits(.isHeader)
    .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
    .sensoryFeedback(Feedback.selection, trigger: collapsed)
    if !collapsed {
      ForEach(group.items) { item in
        ChatRow(item: item, archived: archived, compact: compact, changed: changed)
      }
    }
  }
}

private extension Session {
  func hasNewUpdate(_ item: Item) -> Bool {
    item.date == latestUpdate?.date && item.date > lastSeenUpdate
  }
}

private struct ChatIndicators: View {
  let items: [Item]
  @Environment(Session.self) private var m

  var body: some View {
    if let call = m.liveVoice, items.contains(where: { $0.id == call.thread }) {
      Image(systemName: "phone.fill").glyph(13).foregroundStyle(VoiceStyle.mint)
        .accessibilityLabel("Call in progress")
    }
    if items.contains(where: { m.chatActivity.running[$0.id] != nil }) {
      LoadingMark().controlSize(.small).accessibilityLabel("In progress")
    }
    if items.contains(where: { m.chatActivity.unread.contains($0.id) || m.hasNewUpdate($0) }) {
      Circle().fill(Ink.Data.water).frame(width: 7, height: 7).accessibilityLabel("Unread reply")
    }
  }
}

enum ChatChange {
  case rename(String)
  case archive(Bool)
  case delete
}

struct ChatRow: View {
  let item: Item
  let archived: Bool
  var compact = true
  var changed: () -> Void = {}
  @Environment(Session.self) private var m
  @State private var editing = false
  @State private var title = ""
  @State private var deleting = false
  @State private var issue: String?
  @State private var pending = false
  var body: some View {
    HStack(spacing: Measure.gap) {
      Button {
        Task {
          if m.hasNewUpdate(item), m.chatActivity.running[item.id] == nil { await m.openUpdates() }
          else { await m.open(item) }
        }
      } label: {
        HStack(spacing: Measure.gap) {
          Text(item.title).lineLimit(compact ? 1 : 2).multilineTextAlignment(.leading).tracking(
            -0.2)
          Spacer(minLength: 0)
          ChatIndicators(items: [item])
        }.frame(minHeight: 48).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityIdentifier(compact ? "Recent chat" : "Chat")
        .accessibilityAddTraits(item.id == m.thread ? .isSelected : [])
        .contextMenu { actions }
      if !compact {
        Menu {
          actions
        } label: {
          Image(systemName: "ellipsis").glyph(16).frame(width: Measure.hit, height: Measure.hit)
        }.accessibilityLabel("Manage " + item.title)
      }
    }.background {
      if item.id == m.thread {
        RoundedRectangle(cornerRadius: Measure.inset, style: .continuous)
          .fill(Ink.primary.opacity(0.10)).padding(.horizontal, -Measure.gap)
      }
    }.disabled(pending)
      .alert("Rename chat", isPresented: $editing) {
        TextField("Title", text: $title)
        Button("Cancel", role: .cancel) {}
        Button("Save") { apply(.rename(title)) }.disabled(
          title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || title.unicodeScalars.count > 120)
      }.alert("Delete this chat?", isPresented: $deleting) {
        Button("Cancel", role: .cancel) {}
        Button("Delete", role: .destructive) { apply(.delete) }
      } message: {
        Text(
          "This permanently deletes “\(item.title)” and its messages. Saved copies and mail drafts stay."
        )
      }
      .alert(
        "Couldn’t change chat",
        isPresented: Binding(get: { issue != nil }, set: { _ in issue = nil })
      ) {
        Button("OK") {}
      } message: {
        Text(issue ?? "")
      }
  }
  @ViewBuilder private var actions: some View {
    Button("Rename", systemImage: "pencil") {
      title = item.title
      editing = true
    }
    Button(
      archived ? "Restore" : "Archive",
      systemImage: archived ? "arrow.uturn.backward" : "archivebox"
    ) { apply(.archive(!archived)) }.disabled(m.liveVoice?.thread == item.id)
    Button("Delete", systemImage: "trash", role: .destructive) { deleting = true }
      .disabled(m.liveVoice?.thread == item.id)
  }
  private func apply(_ action: ChatChange) {
    pending = true
    Task {
      defer { pending = false }
      do {
        try await m.changeChat(item, action: action)
        changed()
      } catch { issue = error.localizedDescription }
    }
  }
}

struct ChatHistory: View {
  @Environment(Session.self) private var m
  @State private var archived = false
  @State private var rows: [Item] = []
  @State private var error: String?
  @State private var loading = false
  @State private var more = false
  @State private var request = UUID()
  var body: some View {
    VStack {
      Picker("Chats", selection: $archived) {
        Text("Active").tag(false)
        Text("Archived").tag(true)
      }.pickerStyle(.segmented).padding(.horizontal, Measure.gutter)
        .sensoryFeedback(Feedback.selection, trigger: archived)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(LibraryGroup.sections(rows), id: \.title) { group in
            ChatSection(group: group, archived: archived, compact: false) {
              Task { await load(reset: true) }
            }
          }
          if let error {
            Text(error).font(TypeStyle.detail).foregroundStyle(Ink.warning)
            Button("Try again") { Task { await load(reset: true) } }.frame(minHeight: Measure.hit)
          } else if loading {
            if rows.isEmpty { LoadingRows("Loading chats") }
            else { WorkingLabel(title: "Loading chats") }
          } else if rows.isEmpty {
            ContentUnavailableView(archived ? "No archived chats" : "No active chats",
                                   systemImage: archived ? "archivebox" : "bubble.left")
          } else if more {
            Button("Older chats") { Task { await load(reset: false) } }
              .frame(minHeight: Measure.hit).foregroundStyle(Ink.Data.water)
          }
        }.padding(.horizontal, Measure.gutter).padding(.bottom, Measure.gutter)
      }.id(archived).refreshable { await load(reset: true) }
    }.readingPage().task(id: archived) {
      rows = []
      await load(reset: true)
    }
  }
  private func load(reset: Bool) async {
    guard let c = m.connection else { return }
    let id = UUID()
    request = id
    loading = true
    error = nil
    let size = reset ? max(30, rows.count) : 30
    let offset = reset ? 0 : rows.count
    defer { if request == id { loading = false } }
    do {
      var result: [Item] = []
      repeat {
        let batch: [Item] = try await c.fetch(
          "threads",
          params: [
            "archived": String(archived), "offset": String(offset + result.count), "limit": "30",
          ])
        guard request == id, !Task.isCancelled, c == m.connection else { return }
        result += batch
        more = batch.count == 30
      } while more && result.count < size
      if reset {
        rows = result
      } else {
        let ids = Set(rows.map(\.id))
        rows += result.filter { !ids.contains($0.id) }
      }
    } catch {
      if request == id, !Task.isCancelled { self.error = error.localizedDescription }
    }
  }
}
