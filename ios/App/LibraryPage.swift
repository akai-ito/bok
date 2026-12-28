import SwiftUI
import ParallaxLogic

struct LibraryPage: View {
  @Environment(Session.self) private var m
  @Environment(\.dynamicTypeSize) private var size
  @State private var selection = LibrarySection.saved
  @State private var bookmarks: [Item]?
  @State private var problem: String?
  @State private var request = UUID()
  @State private var notebook = false
  private var practice = PracticeWords()
  #if DEBUG
    @State private var lab = false
  #endif

  private var visible: Bool { m.area == .library && m.sheet == nil && !notebook }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Measure.gutter) {
        if m.connection != nil {
          if !m.drafts.isEmpty { drafts }
          work
        }
        shortcuts
        LibraryPicker(selection: $selection)
        if selection == .saved {
          saved
        } else {
          discoveries
        }
        words
        diagnostics
      }
      .padding(.horizontal, Measure.gutter).padding(.top, 76).padding(.bottom, Measure.gutter)
      .buttonStyle(.plain)
    }
    .task(id: visible) {
      if visible {
        async let home: Void = m.refresh()
        await load()
        await home
      }
    }
    .refreshable {
      await m.refresh()
      if visible { await load() }
    }
    .sheet(isPresented: $notebook) {
      if let connection = m.connection {
        NavigationStack {
          MemoryPages(connection: connection)
            .toolbar {
              ToolbarItem(placement: .confirmationAction) {
                Button("Done") { notebook = false }
              }
            }
        }
      }
    }
  }

  private var work: some View {
    let latest = m.latestUpdate
    return Button {
      Task { await m.openUpdates() }
    } label: {
      VStack(alignment: .leading, spacing: Measure.inset) {
        HStack {
          Label("Assistant Updates", systemImage: "sparkles")
            .font(TypeStyle.filter).foregroundStyle(Ink.passage)
          Spacer()
          if let latest, let when = LibraryGroup.date(latest.date), !size.isAccessibilitySize {
            Text(when, style: .relative).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          }
          arrow
        }
        if let latest {
          let text = latest.body.replacingOccurrences(
            of: #"^(Assistant [Uu]pdates?[: ]*\s*)+"#, with: "", options: .regularExpression)
          Text(verbatim: LibraryMarkdown.preview(text))
            .font(.system(.title3, design: .serif)).lineSpacing(2).lineLimit(3)
        } else {
          Text("Updates from your connected accounts will appear here.")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
      }.padding(Measure.content).frame(maxWidth: .infinity, alignment: .leading)
        .background {
          RoundedRectangle(cornerRadius: Measure.cardRadius, style: .continuous)
            .fill(LinearGradient(colors: [Ink.Figure.gold.opacity(0.16), Ink.underlay],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
        }.contentShape(Rectangle()).multilineTextAlignment(.leading)
    }.accessibilityLabel("Assistant Updates").accessibilityValue(LibraryMarkdown.preview(latest?.body ?? ""))
  }

  private var arrow: some View {
    Image(systemName: "chevron.right").glyph(12).foregroundStyle(Ink.secondary)
      .accessibilityHidden(true)
  }

  private var drafts: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        m.sheet = .draft
      } label: {
        HStack(spacing: Measure.gap) {
          Image(systemName: "square.and.pencil")
          Text("Review drafts").font(TypeStyle.headline)
          Text(m.drafts.count.formatted()).font(TypeStyle.filter)
          Spacer()
          arrow
        }.foregroundStyle(Ink.review).frame(minHeight: Measure.hit).contentShape(Rectangle())
      }.accessibilityLabel("Review drafts").accessibilityValue(m.drafts.count.formatted())
      ForEach(m.drafts.prefix(2)) { draft in
        if draft.id != m.drafts.first?.id { Divider() }
        Button {
          Task { await m.review(draft.id) }
        } label: {
          VStack(alignment: .leading, spacing: Measure.tight) {
            Text(draft.title).font(TypeStyle.label).lineLimit(1)
            Text(verbatim: m.localEdits[draft.id] ?? draft.body)
              .font(TypeStyle.detail).foregroundStyle(Ink.secondary).lineLimit(2)
          }.frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
            .padding(.vertical, Measure.inset).multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
      }
    }
  }

  private var saved: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Recently saved").font(TypeStyle.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        if m.connection != nil {
          Button {
            m.sheet = .saved
          } label: {
            HStack(spacing: Measure.tight) {
              Text("All saved").font(TypeStyle.filter)
              arrow
            }.foregroundStyle(Ink.secondary).frame(minHeight: Measure.hit)
          }
        }
      }
      if m.connection == nil {
        Button("Connect in Settings") { m.sheet = .settings }
          .font(TypeStyle.detail).frame(minHeight: Measure.hit)
      } else if let problem {
        Text(problem).font(TypeStyle.detail).foregroundStyle(Ink.warning)
        Button("Try again") { Task { await load() } }.frame(minHeight: Measure.hit)
      } else if let bookmarks {
        if bookmarks.isEmpty {
          Text("Bookmark an answer, a quote or a discovery to keep it here.")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            .padding(.bottom, Measure.inset)
        }
        ForEach(bookmarks) { item in
          if item.id != bookmarks.first?.id { Divider() }
          let discovery = item.meta?.link != nil && item.meta?.origin != nil
          Button {
            m.libraryItem = item
            m.sheet = .saved
          } label: {
            BookmarkLabel(
              title: item.meta?.restricted == true ? "Private bookmark" : item.displayTitle,
              source: discovery ? "From Discoveries" : item.meta?.from ?? item.source,
              discovery: discovery)
          }
        }
      } else {
        WorkingLabel(title: "Loading saved items").padding(.vertical, Measure.content)
      }
    }
  }

  private var shortcuts: some View {
    let layout = size.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: Measure.gap))
      : AnyLayout(HStackLayout(spacing: Measure.gap))
    return layout {
      shortcut("Mail", symbol: "tray", colour: Ink.Figure.blue) { m.sheet = .mail }
      shortcut("Messages", symbol: "bubble.left.and.bubble.right", colour: Ink.Figure.teal) {
        m.sheet = .message
      }
      if m.connection != nil {
        shortcut("Notebook", symbol: "book.closed", colour: Ink.Figure.gold) { notebook = true }
      }
    }
  }

  private var words: some View {
      HStack {
        Button {
          m.sheet = .words
        } label: {
          HStack(spacing: Measure.inset) {
            Image(systemName: "character.book.closed").glyph()
            Text("Word practice").font(TypeStyle.detail)
            Spacer(minLength: 0)
            if let word = practice.current {
              Text(word).font(.system(.body, design: .serif)).foregroundStyle(Ink.passage)
                .lineLimit(1).layoutPriority(-1)
            }
          }.frame(minHeight: Measure.hit).contentShape(Rectangle())
        }.accessibilityLabel("Word practice").accessibilityValue(practice.current ?? "Add a word")
        if practice.words.count > 1 {
          Button {
            practice.next()
          } label: {
            Image(systemName: "arrow.right").glyph(16)
              .frame(width: Measure.hit, height: Measure.hit)
          }.accessibilityLabel("Next word")
        }
      }
  }

  private func shortcut(_ title: String, symbol: String, colour: Color,
                        open: @escaping () -> Void) -> some View {
    Button(action: open) {
      let layout = size.isAccessibilitySize
        ? AnyLayout(HStackLayout(spacing: Measure.inset))
        : AnyLayout(VStackLayout(spacing: Measure.gap))
      layout {
        Image(systemName: symbol).glyph(22).foregroundStyle(colour).frame(height: 28)
        Text(title).font(TypeStyle.filter)
      }
      .frame(maxWidth: .infinity, minHeight: Measure.hit)
      .padding(.vertical, Measure.inset).background(Ink.surface, in: .rect(cornerRadius: Measure.artRadius))
      .contentShape(Rectangle())
    }.accessibilityLabel(title)
  }

  private var diagnostics: some View {
    VStack(alignment: .leading, spacing: 0) {
      Divider().padding(.bottom, Measure.inset)
      DisclosureGroup("Utilities") {
      Button {
        m.sheet = .usage
      } label: {
        Label("Server activity", systemImage: "chart.bar")
          .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
          .contentShape(Rectangle())
      }
      #if DEBUG
        Button {
          lab = true
        } label: {
          Label("Design Lab", systemImage: "swatchpalette")
            .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
            .contentShape(Rectangle())
        }.fullScreenCover(isPresented: $lab) {
          Specimens(embedded: true).preferredColorScheme(.dark)
        }
      #endif
      }
    }.font(TypeStyle.detail).foregroundStyle(Ink.secondary)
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
          Text(item.displayTitle).font(.system(.title2, design: .serif))
          Text(LibraryMarkdown.preview(item.meta?.topic ?? item.source)).font(TypeStyle.caption)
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
