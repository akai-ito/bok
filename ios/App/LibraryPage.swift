import SwiftUI
import ParallaxLogic

private extension Ink { static let libraryTile = Color(white: 0.135) }

struct LibraryPage: View {
  @Environment(Session.self) private var m
  @Environment(\.dynamicTypeSize) private var size
  @State private var selection = LibrarySection.saved
  @State private var bookmarks: [Item]?
  @State private var problem: String?
  @State private var request = UUID()
  @State private var notebook = false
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
    let unread = (latest?.date ?? "") > m.lastSeenUpdate
    return Button {
      Task { await m.openUpdates() }
    } label: {
      VStack(alignment: .leading, spacing: Measure.inset) {
        HStack {
          if unread { Circle().fill(Ink.Data.water).frame(width: 7, height: 7) }
          Label("Assistant Updates", systemImage: "sparkles")
            .font(TypeStyle.filter).foregroundStyle(Ink.passage)
          Spacer()
          if let latest, let when = LibraryGroup.date(latest.date), !size.isAccessibilitySize {
            Text(when, format: Calendar.current.isDateInToday(when) ? .dateTime.hour().minute() : .dateTime.day().month(.abbreviated)).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          }
          arrow
        }
        if let latest {
          let text = latest.body.replacingOccurrences(
            of: #"^(Assistant [Uu]pdates?[: ]*\s*)+"#, with: "", options: .regularExpression)
          Text(verbatim: LibraryMarkdown.preview(text))
            .font(unread ? TypeStyle.cardTitle : TypeStyle.detail)
            .foregroundStyle(unread ? Ink.primary : Ink.secondary).lineLimit(unread ? 2 : 1)
        } else {
          Text("Updates from your connected accounts will appear here.")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
      }.padding(Measure.content).frame(maxWidth: .infinity, alignment: .leading)
        .background {
          RoundedRectangle(cornerRadius: Measure.cardRadius, style: .continuous)
            .fill(LinearGradient(colors: [Ink.Figure.gold.opacity(unread ? 0.13 : 0.025), Ink.underlay],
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

  private func shortcut(_ title: String, symbol: String, colour: Color, open: @escaping () -> Void) -> some View {
    Button(action: open) {
      let layout = size.isAccessibilitySize
        ? AnyLayout(HStackLayout(spacing: Measure.gap))
        : AnyLayout(VStackLayout(alignment: .leading, spacing: Measure.content))
      layout {
        Image(systemName: symbol + ".fill").symbolRenderingMode(.hierarchical)
          .font(.title2).foregroundStyle(colour).accessibilityHidden(true)
        Text(title).font(TypeStyle.filter).fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
      .padding(Measure.inset)
      .background(Ink.libraryTile, in: .rect(cornerRadius: Measure.cardRadius, style: .continuous))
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
    DiscoveryComposer()
    if m.connection == nil {
      Button {
        m.libraryItem = nil
        m.sheet = .train
      } label: {
        Label("All discoveries", systemImage: "arrow.right")
          .frame(maxWidth: .infinity, minHeight: Measure.hit).background(Ink.surface, in: Capsule())
      }
    } else {
      DiscoveryFeed()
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
