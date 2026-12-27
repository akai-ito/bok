import SwiftUI

struct LibraryPage: View {
  @Environment(Session.self) private var m
  @State private var selection = LibrarySection.saved
  @State private var bookmarks: [Item]?
  @State private var problem: String?
  @State private var request = UUID()
  private var practice = PracticeWords()

  private var showingSaved: Bool {
    m.area == .library && m.sheet == nil && selection == .saved
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Measure.gutter) {
        LibraryPicker(selection: $selection)
        if selection == .saved {
          saved
        } else {
          discoveries
        }
        LibraryShortcuts(
          word: practice.current, draftCount: m.drafts.count,
          practice: { m.sheet = .words },
          next: practice.words.count > 1 ? { practice.next() } : nil,
          mail: { m.sheet = .mail },
          drafts: {
            if m.drafts.count == 1, let draft = m.drafts.first {
              Task { await m.review(draft.id) }
            } else {
              m.sheet = .draft
            }
          },
          messages: { m.sheet = .message })
      }.padding(.horizontal, 18).padding(.top, 76).padding(.bottom, Measure.gutter)
        .buttonStyle(.plain)
    }
    .task(id: showingSaved) {
      if showingSaved { await load() }
    }
    .refreshable {
      await m.refresh()
      if showingSaved { await load() }
    }
  }

  @ViewBuilder private var saved: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Recently saved").font(TypeStyle.caption.weight(.medium))
        .foregroundStyle(Ink.secondary).accessibilityAddTraits(.isHeader)
        .padding(.bottom, Measure.tight)
      if m.connection == nil {
        Text("Connect in Settings to see saved items.").font(TypeStyle.detail)
          .foregroundStyle(Ink.secondary).padding(.vertical, Measure.content)
      } else if let problem {
        Text(problem).font(TypeStyle.detail).foregroundStyle(Ink.warning)
        Button("Try again") { Task { await load() } }.frame(minHeight: Measure.hit)
      } else if let bookmarks {
        if bookmarks.isEmpty {
          Text("Save a chat answer or a discovery to find it here.")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            .padding(.vertical, Measure.content)
        }
        ForEach(bookmarks) { item in
          if item.id != bookmarks.first?.id { Divider() }
          let discovery = item.meta?.link != nil && item.meta?.origin != nil
          Button {
            m.libraryItem = item
            m.sheet = .saved
          } label: {
            BookmarkLabel(
              title: item.meta?.restricted == true ? "Private bookmark" : item.title,
              source: discovery
                ? "From Discoveries"
                : item.meta?.from == "Conversation" ? "From a chat" : item.source,
              discovery: discovery)
          }
        }
      } else {
        WorkingLabel(title: "Loading saved items").padding(.vertical, Measure.content)
      }
    }
    if m.connection == nil {
      action("Settings", symbol: "gearshape") { m.sheet = .settings }
    } else {
      action("All saved", symbol: "arrow.right") { m.sheet = .saved }
    }
  }

  @ViewBuilder private var discoveries: some View {
    if let item = m.featured ?? m.findings.first {
      Button {
        m.libraryItem = item
        m.sheet = .train
      } label: {
        VStack(alignment: .leading, spacing: Measure.inset) {
          DiscoveryArt(item: item).frame(maxWidth: .infinity).frame(height: 142)
            .background(Ink.surface, in: .rect(cornerRadius: Measure.cardRadius))
            .clipShape(.rect(cornerRadius: Measure.cardRadius)).accessibilityHidden(true)
          Text(item.title).font(.system(.title2, design: .serif))
          Text(item.meta?.topic ?? item.source).font(TypeStyle.caption)
            .foregroundStyle(Ink.secondary)
        }.multilineTextAlignment(.leading).contentShape(Rectangle())
      }
    }
    DiscoveryComposer()
    action("All discoveries", symbol: "arrow.right") { m.sheet = .train }
  }

  private func action(_ title: String, symbol: String, open: @escaping () -> Void) -> some View {
    Button(action: open) {
      HStack(spacing: Measure.gap) {
        Text(title).font(TypeStyle.filter)
        Image(systemName: symbol).glyph(16)
      }.frame(maxWidth: .infinity, minHeight: Measure.hit).background(Ink.surface, in: Capsule())
        .contentShape(Capsule())
    }
  }

  private func load() async {
    guard let connection = m.connection else { return }
    let id = UUID()
    request = id
    problem = nil
    do {
      let result: [Item] = try await connection.fetch(
        "search", params: ["kind": "saved", "limit": "3", "offset": "0", "q": ""])
      guard !Task.isCancelled, request == id, m.connection == connection else { return }
      bookmarks = result
    } catch {
      guard !Task.isCancelled, request == id, m.connection == connection else { return }
      bookmarks = nil
      problem = error.localizedDescription
    }
  }
}

struct PracticeWords: DynamicProperty {
  @AppStorage("practice") private var terms = ""
  @AppStorage("practiceIndex") private var index = 0
  @Environment(\.reducedMotion) private var reduce
  var words: [String] { terms.split(separator: "\n").map(String.init) }
  var current: String? { words.isEmpty ? nil : words[index % words.count] }

  func next() {
    guard words.count > 1 else { return }
    withAnimation(Rhythm.tap(reduce)) { index = (index + 1) % words.count }
  }

  func add(_ word: String) {
    if let existing = words.firstIndex(where: {
      $0.localizedCaseInsensitiveCompare(word) == .orderedSame
    }) {
      index = existing
    } else {
      index = words.count
      terms += word + "\n"
    }
  }
}
