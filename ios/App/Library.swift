import ParallaxLogic
import SwiftUI

struct Sidebar: View {
  @Environment(Session.self) private var m
  @Environment(\.solidControls) private var solid
  #if DEBUG
    @State private var lab = false
  #endif

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(Area.allCases) { area in
          Button {
            m.area = area
            m.menu = false
          } label: {
            HStack(spacing: 15) {
              Group {
                if area == .home {
                  HomeGlyph().stroke(
                    style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                } else {
                  Image(systemName: area.symbol).glyph(20)
                }
              }.frame(width: 22, height: 22)
              Text(area.rawValue).font(TypeStyle.title).tracking(-0.35)
              Spacer()
            }.frame(minHeight: 54).contentShape(Rectangle())
          }.accessibilityLabel(area.rawValue).accessibilityAddTraits(
            m.area == area ? .isSelected : [])
        }
        Button {
          m.menu = false
          m.sheet = .usage
        } label: {
          Label("Server activity", systemImage: "chart.bar")
            .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
            .contentShape(Rectangle())
        }
        #if DEBUG
          Button { lab = true } label: {
            Label("Design Lab", systemImage: "swatchpalette")
              .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
              .contentShape(Rectangle())
          }.fullScreenCover(isPresented: $lab) {
            Specimens(embedded: true).preferredColorScheme(.dark)
          }
        #endif
        Color.clear.frame(height: 22)
        if m.recent.isEmpty {
          if m.connection == nil {
            Text("Connect in Settings to see your chats.").foregroundStyle(Ink.secondary)
          } else if let warning = m.warning {
            Text(warning).font(.callout).foregroundStyle(Ink.warning)
            Button("Try again") {
              m.warning = nil
              Task { await m.refresh() }
            }.frame(minHeight: Measure.hit)
          } else if m.lastRefresh == .distantPast {
            WorkingLabel(title: "Loading chats")
          } else {
            Text("No recent chats.").foregroundStyle(Ink.secondary)
          }
        }
        ForEach(LibraryGroup.sections(m.recent)) { group in
          Text(group.title).libraryHeading()
          ForEach(group.items) { item in
            let current = item.id == m.thread
            Button {
              Task { await m.open(item) }
            } label: {
              HStack(spacing: 10) {
                Text(item.title).lineLimit(1).tracking(-0.2)
                Spacer(minLength: 0)
                if current { Image(systemName: "checkmark").glyph(14).foregroundStyle(Ink.accent) }
              }.frame(minHeight: 48).contentShape(Rectangle())
            }.accessibilityAddTraits(current ? .isSelected : [])
          }
        }
      }.padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 36)
    }
    .refreshable { await m.refresh() }
    .simultaneousGesture(
      DragGesture(minimumDistance: 20).onEnded { value in
        let delta = value.translation
        if -delta.width > abs(delta.height) * 1.5,
          delta.width < -55 || (delta.width < -15 && value.predictedEndTranslation.width < -105)
        {
          m.menu = false
        }
      }
    )
    .safeAreaInset(edge: .bottom, spacing: 0) {
      HStack {
        Button("New", systemImage: "square.and.pencil") { m.fresh() }
          .buttonStyle(.glassProminent).tint(.white).foregroundStyle(.black).controlSize(.large)
          .accessibilityLabel("New chat")
        Spacer()
        HStack(spacing: 6) {
          Button {
            m.sheet = .search
          } label: {
            Image(systemName: "magnifyingglass").glyph().frame(width: 46, height: 48)
          }.accessibilityLabel("Search").accessibilityIdentifier("Search")
          Button {
            m.sheet = .settings
          } label: {
            Image(systemName: "gearshape").glyph(19).frame(width: 46, height: 48)
          }.accessibilityLabel("Settings")
        }.padding(.horizontal, 5).glass(24)
      }.padding(.horizontal, 26).padding(.bottom, 12).controlBackdrop()
    }
    .background {
      LinearGradient(
        colors: [Ink.drawer.opacity(solid ? 1 : 0.91), .black.opacity(solid ? 1 : 0.71)],
        startPoint: .leading, endPoint: .trailing
      ).ignoresSafeArea()
    }
    .accessibilityAction(.escape) { m.menu = false }
  }
}

struct Destination: View {
  @Environment(Session.self) var m
  let page: Sheet
  var body: some View {
    NavigationStack {
      Group {
        switch page {
        case .settings: SettingsView()
        case .usage: UsagePage()
        case .saved:
          if let item = m.libraryItem, item.kind == "saved" {
            ItemPage(item: item) { _ in m.sheet = nil }
          } else {
            IndexPage(page: page)
          }
        case .train:
          if let item = m.libraryItem, item.kind == "discovery" {
            FindingPage(item: item)
          } else {
            DiscoveriesPage()
          }
        case .finding:
          if let item = m.featured { FindingPage(item: item) }
        case .workout: Training()
        case .draft:
          if let target = m.editing {
            ItemPage(item: target)
          } else {
            IndexPage(page: page)
          }
        case .passage:
          ScrollView { DailyPassage().padding(Measure.gutter) }.frame(maxWidth: .infinity)
        case .words: Practice()
        default: IndexPage(page: page)
        }
      }.background(Ink.canvas).navigationTitle(page.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) { Button("Done") { m.sheet = nil } }
        }
    }.presentationDragIndicator(.visible)
  }
}

extension Text {
  fileprivate func libraryHeading() -> some View {
    font(.subheadline.weight(.medium)).foregroundStyle(Ink.secondary)
      .padding(.top, 16).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
  }
}

struct LibraryGroup: Identifiable {
  let title: String
  var id: String { items.first?.id ?? title }
  var items: [Item]

  static func date(_ value: String) -> Date? {
    if value.count == 10 {
      let fields = value.split(separator: "-").compactMap { Int($0) }
      guard fields.count == 3 else { return nil }
      return Calendar.current.date(
        from: DateComponents(year: fields[0], month: fields[1], day: fields[2]))
    }
    let format = Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains("."))
    return try? format.parse(value)
  }

  static func sections(_ rows: [Item]) -> [Self] {
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: .now)
    var result: [Self] = []
    for row in rows {
      let label: String
      if let time = date(row.date) {
        let day = calendar.startOfDay(for: time)
        switch calendar.dateComponents([.day], from: day, to: today).day ?? 0 {
        case ..<0: label = "Upcoming"
        case 0: label = "Today"
        case 1: label = "Yesterday"
        case 2...6: label = "Previous 7 days"
        default: label = time.formatted(.dateTime.month(.wide).year())
        }
      } else {
        label = "Undated"
      }
      if result.last?.title != label { result.append(Self(title: label, items: [])) }
      result[result.count - 1].items.append(row)
    }
    return result
  }
}

struct IndexPage: View {
  @Environment(Session.self) private var m
  let page: Sheet
  @State private var query = ""
  @State private var requested = ""
  @State private var scope = ""
  private var requestKey: String { scope + "/" + term }
  private let sources = [
    ("", "All"), ("chat", "Bok chats"), ("memory", "Notebook"), ("message", "Messages"),
    ("mail", "Mail"), ("event", "Plans"), ("contact", "Contacts"), ("saved", "Saved"),
    ("discovery", "Discoveries"),
  ]
  @State private var rows: [Item] = []
  @State private var problem: String?
  @State private var loading = true
  @State private var loaded = false
  @State private var pending: [String] = []
  @FocusState private var searchFocused: Bool
  @State private var nextOffset: Int?
  @State private var requestID = UUID()
  private var batch: Int { page == .mail && term.isEmpty ? 12 : 30 }

  private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var prompt: String {
    switch page {
    case .search: "Search everything"
    case .attach: "Mail, messages, plans or saved items"
    default: "Search " + page.title.lowercased()
    }
  }

  var body: some View {
    hits
    .background([Sheet.saved, .mail, .draft].contains(page) ? Ink.reading : Color.clear)
    .searchable(text: $query, prompt: prompt)
    .onAppear {
      if page == .search && requested.isEmpty { query = m.searchTerm; scope = m.searchScope }
    }
    .onChange(of: query) { _, value in if page == .search { m.searchTerm = value } }
    .onChange(of: scope) { _, value in if page == .search { m.searchScope = value } }
    .searchFocused($searchFocused)
    .scrollDismissesKeyboard(.interactively)
    .refreshable { await load(offset: 0) }
    .task(id: requestKey) {
      // A pop from a result should retain the page, scroll position and search.
      guard !loaded || requestKey != requested else { return }
      if page == .search && !loaded && m.connection != nil { searchFocused = true }
      if !term.isEmpty {
        do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
      }
      await load(offset: 0)
    }
  }

  private var hits: some View {
    ScrollView {
      if page == .attach && term.isEmpty {
        AreaAttachment().padding(.horizontal, Measure.gutter)
      }
      if page == .search && m.connection != nil {
        ScopeStrip(values: sources, selection: $scope)
          .padding(.leading, Measure.content).padding(.bottom, Measure.tight)
      }
      LazyVStack(alignment: .leading, spacing: 0) {
        if m.connection == nil {
          Text("Connect a server to see \(page == .attach ? "attachments" : page.title.lowercased()).")
            .foregroundStyle(Ink.secondary)
          NavigationLink("Settings") { SettingsView().navigationTitle("Settings") }
        } else {
          if page == .search && scope == "mail" {
            NavigationLink { MailboxSearch() } label: {
              Label("Search mailbox folders", systemImage: "folder")
                .font(TypeStyle.filter).frame(minHeight: Measure.hit)
            }
          }
          if let problem, requested == requestKey {
            Text(problem).foregroundStyle(Ink.warning).font(TypeStyle.detail)
            Button("Try again") { Task { await load(offset: 0) } }
              .frame(minHeight: Measure.hit).disabled(loading)
          }
          if loading || requested != requestKey {
            if rows.isEmpty || requested != requestKey {
              LoadingRows(progressLabel)
            } else {
              WorkingLabel(title: progressLabel).padding(.vertical, Measure.gap)
            }
          }
          if requested == requestKey {
            if page == .search && scope.isEmpty && term.isEmpty && !rows.isEmpty {
              Text("Recent chats").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
                .padding(.vertical, Measure.gap)
            }
            if page == .attach && !rows.isEmpty {
              Text("Choose an item to add to your question.")
                .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
                .padding(.vertical, Measure.gap)
            }
            ForEach(rows) { item in result(item) }
            if !loading && problem == nil {
              if let nextOffset {
                Button("Show more") { Task { await load(offset: nextOffset) } }
                  .frame(maxWidth: .infinity, minHeight: Measure.hit)
              } else if rows.isEmpty {
                ContentUnavailableView(
                  term.isEmpty ? emptyTitle : "No matches",
                  systemImage: term.isEmpty && page == .draft ? "checkmark.circle" : "magnifyingglass",
                  description: term.isEmpty ? nil : Text("Try a name or a few words from the original."))
                  .padding(.top, Measure.hit)
              }
            }
          }
        }
      }.buttonStyle(.plain).padding(.horizontal, Measure.gutter)
    }
  }

  private var progressLabel: String {
    if requested == requestKey && !pending.isEmpty {
      return "Still checking " + pending.formatted(.list(type: .and))
    }
    if !term.isEmpty {
      if page == .search, !scope.isEmpty, let name = sources.first(where: { $0.0 == scope })?.1 {
        return "Searching " + name
      }
      return "Searching your sources"
    }
    return page == .mail ? "Checking your inboxes" : "Finding recent items"
  }

  private var emptyTitle: String {
    switch page {
    case .draft: "No drafts to review"
    case .saved: "Nothing saved yet"
    case .attach: "Nothing to attach yet"
    default: "Nothing here yet"
    }
  }

  @ViewBuilder private func result(_ item: Item) -> some View {
    if page == .attach {
      Button {
        m.attach(item)
        m.sheet = nil
        m.composerFocused = true
      } label: {
        HStack(spacing: 12) {
          LibraryRow(item: item, query: term)
          Image(systemName: "plus.circle").glyph(21).foregroundStyle(Ink.accent)
        }.contentShape(Rectangle())
      }.accessibilityHint("Adds this item to your question")
    } else if item.kind == "message" {
      NavigationLink { MessageMatch(item: item) } label: {
        LibraryRow(item: item, query: term)
      }.accessibilityIdentifier("Message result")
    } else if item.kind == "memory", let connection = m.connection, let id = item.meta?.linked {
      NavigationLink { MemoryPage(connection: connection, id: id) } label: {
        LibraryRow(item: item, query: term)
      }.accessibilityIdentifier("Notebook result")
    } else if item.kind == "chat" {
      Button {
        Task { await m.open(item) }
      } label: {
        LibraryRow(item: item, query: term)
      }.accessibilityIdentifier("Chat result")
    } else if item.kind == "discovery" {
      NavigationLink {
        FindingPage(item: item)
      } label: {
        LibraryRow(item: item, query: term)
      }
    } else {
      NavigationLink {
        ItemPage(item: item) { updated in
          if let updated {
            replace(rows.map { $0.id == updated.id ? updated : $0 })
          } else {
            replace(rows.filter { $0.id != item.id })
            if let offset = nextOffset { nextOffset = max(0, offset - 1) }
          }
        }
      } label: {
        if page == .saved && term.isEmpty {
          let source = item.meta?.from ?? item.meta?.publisher ?? item.source
          let date = LibraryGroup.date(item.date)?.formatted(date: .abbreviated, time: .omitted)
          ReadingRow(
            title: item.displayTitle, preview: item.displayPreview,
            detail: [source, date].compactMap { $0 }.joined(separator: " · "))
        } else if page == .mail && term.isEmpty {
          HStack(alignment: .top, spacing: Measure.inset) {
            ContactAvatar(item: item, diameter: 36).padding(.top, Measure.inset)
            let name = item.meta?.name ?? item.meta?.address ?? item.source
            let date = LibraryGroup.date(item.date)?.formatted(date: .abbreviated, time: .shortened)
            let detail = [name, name == item.source ? nil : item.source, date].compactMap { $0 }
              .joined(separator: " · ")
            ReadingRow(title: item.displayTitle, preview: item.displayPreview, detail: detail)
          }.contentShape(Rectangle())
        } else {
          LibraryRow(item: item, query: term)
        }
      }.accessibilityIdentifier(item.kind.capitalized + " result")
    }
  }

  private func replace(_ items: [Item]) {
    rows = items
  }

  private func load(offset: Int) async {
    guard let connection = m.connection else { return }
    let key = UUID()
    let search = term
    let queryKey = requestKey
    loaded = false
    requestID = key
    loading = true
    problem = nil
    if offset == 0 { nextOffset = nil }
    defer { if key == requestID { loading = false } }
    do {
      pending = []
      let base = offset == 0 ? [] : rows
      let request = try connection.request("search", params: [
        "q": search, "kind": page == .search ? (scope.isEmpty && search.isEmpty ? "chat" : scope) : page.rawValue,
        "offset": String(offset), "limit": String(batch), "progressive": "true",
      ])
      let (bytes, response) = try await Connection.session.bytes(for: request)
      try connection.check(response)
      var finished = false
      for try await line in bytes.lines {
        guard !Task.isCancelled, key == requestID, requestKey == queryKey, m.connection == connection else { return }
        let result = try JSONDecoder().decode(SearchPage.self, from: Data(line.utf8))
        var items = base
        var seen = Set(items.map(\.id))
        for item in result.items where seen.insert(item.id).inserted {
          if page == .attach && ["chat", "draft", "queued"].contains(item.kind) { continue }
          items.append(item)
        }
        replace(items)
        pending = result.pending.map {
          ["icloud": "iCloud", "gmail": "Gmail", "outlook": "Outlook", "calendar": "Calendar",
           "contacts": "Contacts"][$0] ?? $0
        }
        finished = pending.isEmpty
        problem = result.errors.isEmpty ? nil : result.errors.joined(separator: "\n")
        nextOffset = result.items.count == batch ? offset + result.items.count : nil
        requested = queryKey
        loaded = finished
      }
      if !finished { throw Failure("Search was interrupted. Try again.") }
    } catch {
      if key == requestID && !Task.isCancelled && requestKey == queryKey {
        if queryKey != requested { replace([]) }
        requested = queryKey
        problem = error.localizedDescription
      }
    }
  }
}

struct LibraryRow: View {
  let item: Item
  var query = ""

  private var symbol: String {
    switch item.kind {
    case "message": "bubble.left"
    case "mail": "envelope"
    case "event": "calendar"
    case "contact": "person"
    case "memory": "book.closed"
    case "draft": "square.and.pencil"
    case "chat": "bubble.left.and.bubble.right"
    case "discovery": "safari"
    default: "bookmark"
    }
  }

  private var source: String {
    if item.kind == "message" {
      let who = item.meta?.outgoing == true ? "You" : item.meta?.speaker
      if let who, who != item.title { return item.source + " · " + who }
    }
    if item.kind == "memory" { return "Notebook" }
    if let name = item.meta?.publisher ?? item.meta?.name, !name.isEmpty, name != item.title {
      return item.source + " · " + name
    }
    return item.source
  }

  private var preview: String {
    if item.kind == "contact" {
      let fields = item.meta?.fields ?? []
      let details = ["job", "company", "email", "phone"].compactMap { field in
        fields.first { $0.field == field && !$0.value.isEmpty }?.value
      }
      if !query.isEmpty, let hit = details.first(where: { $0.localizedCaseInsensitiveContains(query) }) {
        return hit
      }
      return details.prefix(2).joined(separator: " · ")
    }
    if query.isEmpty { return item.displayPreview }
    if ["memory", "chat", "saved", "discovery"].contains(item.kind) {
      return LibraryMarkdown.preview(item.body, matching: query)
    }
    let body = item.body
    guard let match = body.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]),
      let start = body.index(match.lowerBound, offsetBy: -22, limitedBy: body.startIndex),
      start > body.startIndex else { return item.displayPreview }
    return "…" + body[start...].prefix(190).split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  private func marked(_ text: String) -> Text {
    var value = AttributedString(text)
    if !query.isEmpty, let range = value.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
      value[range].foregroundColor = Ink.Data.plans
      value[range].inlinePresentationIntent = .stronglyEmphasized
    }
    return Text(value)
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Measure.inset) {
      if ["message", "contact", "mail"].contains(item.kind) {
        ContactAvatar(item: item, diameter: 32)
      } else {
        Image(systemName: symbol).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          .frame(width: 32).accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: Measure.tight) {
        HStack(alignment: .firstTextBaseline, spacing: Measure.gap) {
          marked(item.displayTitle).font(TypeStyle.cardTitle).foregroundStyle(Ink.primary).lineLimit(1)
          Spacer(minLength: 0)
          if item.kind != "contact", let date = LibraryGroup.date(item.date) {
            Text(date, format: Calendar.current.isDateInToday(date)
              ? .dateTime.hour().minute() : .dateTime.day().month(.abbreviated))
              .font(.caption).foregroundStyle(Ink.secondary).fixedSize()
          }
        }
        let detail = preview
        if !detail.isEmpty && detail != item.displayTitle {
          marked(detail).lineLimit(query.isEmpty ? 1 : 2).font(TypeStyle.detail)
            .foregroundStyle(Ink.passage)
        }
        Text(verbatim: source).font(.caption).foregroundStyle(Ink.secondary).lineLimit(1)
      }
    }
    .multilineTextAlignment(.leading).padding(.vertical, Measure.inset)
    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

struct ItemPage: View {
  @Environment(Session.self) private var m
  @Environment(\.dismiss) private var dismiss
  private let initial: Item
  @State private var loaded: Item?
  @State private var loading = false
  @State private var mailError: String?
  private var item: Item { loaded ?? initial }
  let onUpdate: ((Item?) -> Void)?
  @State private var queued: Bool
  private static func archiveKey(_ id: String) -> String { "mail.pendingArchive." + id }

  init(item: Item, onUpdate: ((Item?) -> Void)? = nil) {
    self.initial = item
    self.onUpdate = onUpdate
    _queued = State(
      initialValue: item.kind == "draft"
        && UserDefaults.standard.bool(forKey: Self.archiveKey(item.id)))
  }

  @State private var savedBody: String?
  @State private var original: Item?
  @State private var originalProblem: String?
  @State private var related: [Item] = []
  @State private var saving = false
  @State private var removing = false
  @State private var confirming = false
  @State private var copied = false
  @State private var problem: String?
  @State private var showOriginal = false
  @State private var discoveries = RelatedDiscoveries()
  @State private var leaveTemporary = false

  private var unsent: Bool { item.meta?.isDraft == true }
  private var draft: Bool { item.kind == "draft" && !unsent }
  private var edited: String { m.localEdits[item.id] ?? savedBody ?? item.body }
  private var changed: Bool { edited != (savedBody ?? item.body) }
  private var removeTitle: String { draft ? "Dismiss draft" : "Remove from Saved" }
  private var isReadingPage: Bool { ["mail", "saved", "draft"].contains(item.kind) }
  private var readingDate: String? {
    guard let date = LibraryGroup.date(item.date) else { return nil }
    return date.formatted(date: .abbreviated, time: item.date.count > 10 ? .shortened : .omitted)
  }

  @ViewBuilder var body: some View {
    if item.kind == "contact" {
      ContactRecord(item: item)
    } else if item.kind == "event" {
      EventRecord(item: item)
    } else {
      standardPage
    }
  }

  private var standardPage: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        if let quote = item.quote {
          ReadingHeading(quote.line, eyebrow: "Daily quote", detail: readingDate)
        } else if isReadingPage {
          ReadingHeading(
            item.kind == "saved" ? LibraryMarkdown.inline(item.title) : AttributedString(item.title),
            eyebrow: item.meta?.publisher ?? item.meta?.from ?? item.source,
            detail: readingDate)
        } else {
          HStack {
            Text(item.meta?.publisher ?? item.source)
            if let date = LibraryGroup.date(item.date) {
              Text("·")
              Text(date, style: .date)
              if item.date.count > 10 { Text(date, style: .time) }
            }
          }.font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          item.readingTitle.font(.title2.weight(.medium)).tracking(-0.45)
        }
        if item.kind == "mail" {
          MailPeople(item: item)
          DiscoveryCues(index: discoveries, origin: initial.id)
          if discoveries.unavailable {
            Button("Retry discoveries", systemImage: "arrow.clockwise") {
              Task { await discoveries.load([initial.id], in: m) }
            }.font(TypeStyle.caption).frame(minHeight: Measure.hit)
          }
        }
        if let reason = item.meta?.reason, !reason.isEmpty {
          Text(LibraryMarkdown.inline(reason)).tint(Ink.Data.water).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
        if unsent {
          Label("Unsent draft", systemImage: "square.and.pencil")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
        if draft && queued {
          Label("Already queued in Mail.", systemImage: "envelope.badge")
          Button(saving ? "Archiving…" : "Retry archive") {
            Task { await archive() }
          }.buttonStyle(.glass).disabled(saving)
        } else if draft {
          NativeLinks(
            item: item, edited: edited,
            saveBeforeReview: {
              if changed { await save() }
              return !changed && !removing && !queued
            },
            onQueued: {
              UserDefaults.standard.set(true, forKey: Self.archiveKey(item.id))
              queued = true
              ItemReminder.remove(draft: item.id)
              Task { await archive() }
            }
          ).disabled(saving || removing)
          draftEditor
          if item.meta?.provider != nil {
            ItemReminder(draft: item.id)
            if changed {
              Text("Save your edits to review the threaded reply.").foregroundStyle(Ink.secondary)
            }
            MailboxReply(item: item, edited: edited, finished: finishRemoval)
              .disabled(changed || saving || removing)
          }
        } else if item.kind == "saved", item.meta?.discovery != nil {
          DiscoveryReading(item: item)
        } else {
          reading
        }
        if !related.isEmpty {
          DisclosureGroup("Upcoming with this sender") {
            ForEach(related) { event in
              CalendarLink(item: event) {
                VStack(alignment: .leading, spacing: 4) {
                  Text(event.title).font(TypeStyle.headline)
                  Text(String(event.date.prefix(10)) + " · " + event.body).font(TypeStyle.caption)
                    .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9)
              }
            }
          }
        }
        if let problem { Text(problem).foregroundStyle(Ink.warning).font(TypeStyle.caption) }
        if (draft && !queued) || item.kind == "saved" {
          Divider()
          Button(removing ? "Removing…" : removeTitle, role: .destructive) { confirming = true }
            .tint(Ink.danger)
            .frame(minHeight: Measure.hit).disabled(removing || saving)
            .confirmationDialog(
              removeTitle + "?", isPresented: $confirming, titleVisibility: .visible
            ) {
              Button(removeTitle, role: .destructive) { Task { await remove() } }
              Button("Cancel", role: .cancel) {}
            } message: {
              Text(
                draft
                  ? "This removes the draft without sending anything."
                  : "This removes the bookmark.")
            }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(21)
    }
    .background(isReadingPage ? Ink.reading : Ink.canvas).scrollDismissesKeyboard(.interactively)
    .task(id: initial.id) {
      if initial.kind == "mail" { await discoveries.load([initial.id], in: m) }
    }
    .task(id: item.id) {
      if item.kind == "mail", item.meta?.provider != nil, item.meta?.mailBlocks == nil,
         item.meta?.hasHTML == true || item.meta?.truncated == true {
        await loadFullMessage()
      }
    }
    .task(id: item.id) {
      if !unsent, ["mail", "draft"].contains(item.kind), let c = m.connection,
        item.meta?.address != nil
      {
        do { related = try await c.fetch("related/" + item.id) } catch {
          if !Task.isCancelled {
            problem = "Upcoming events unavailable. " + error.localizedDescription
          }
        }
      }
    }
  }

  private func loadFullMessage() async {
    guard !loading, let c = m.connection else { return }
    let id = item.id
    loading = true
    mailError = nil
    defer { loading = false }
    do {
      let result: Item = try await c.mailbox(id + "/full")
      guard !Task.isCancelled, id == item.id, c == m.connection else { return }
      loaded = result
      onUpdate?(result)
    } catch {
      if !Task.isCancelled { mailError = error.localizedDescription }
    }
  }

  @ViewBuilder private var reading: some View {
    if item.kind == "saved" {
      item.readingBody
    }
    if item.kind == "mail" {
      if loading { WorkingLabel(title: "Opening full message") }
      if let mailError {
        Text(mailError).font(TypeStyle.detail).foregroundStyle(Ink.warning)
        Button("Try again") { Task { await loadFullMessage() } }
      }
      item.readingBody
      if !unsent, item.meta?.complete != true, !loading, mailError == nil {
        Text("Open the original in Mail to reply.")
          .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      }
      Divider()
    }
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10) { actions }
      VStack(alignment: .leading, spacing: 10) { actions }
    }.buttonStyle(.glass).controlSize(item.kind == "mail" ? .regular : .large)
    if item.kind == "mail", item.meta?.provider != nil {
      MailControls(item: item, onUpdate: onUpdate)
      Divider()
    }
    if item.kind == "message" {
      MessageContext(item: item)
    } else if item.kind != "mail" && item.kind != "saved" {
      item.readingBody
    }
    if let why = item.meta?.why, !why.isEmpty {
      DisclosureGroup("Why this?") {
        LibraryReading(why).font(.callout).foregroundStyle(Ink.secondary).padding(.top, 8)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    if let link = item.meta?.link, let url = URL(string: link), url.scheme == "https",
      AnswerMedia.webLink(url), let host = url.host
    {
      Link(destination: url) {
        Label(item.meta?.publisher ?? host, systemImage: "arrow.up.right")
          .frame(minHeight: Measure.hit).foregroundStyle(Ink.accent)
      }
    }
    NativeLinks(item: item, edited: edited)
  }

  @ViewBuilder private var actions: some View {
    Button("Ask about this") { m.ask(about: item) }
    if item.kind == "mail", !unsent, item.meta?.complete == true, item.meta?.outgoing != true {
      Button("Prepare a reply") {
        if m.temporary { leaveTemporary = true } else { m.ask(about: item, draft: true) }
      }
      .confirmationDialog(
        "Leave Temporary chat to prepare a reply?", isPresented: $leaveTemporary,
        titleVisibility: .visible
      ) {
        Button("Leave and prepare reply") { m.ask(about: item, draft: true) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("The temporary conversation will close. The new draft will be saved for review.")
      }
    }
  }

  @ViewBuilder private var draftEditor: some View {
    if let origin = item.meta?.origin {
      DisclosureGroup("Original request", isExpanded: $showOriginal) {
        if let original {
          SelectablePassage(AttributedString(original.body), style: .subheadline, spacing: 3)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        } else if let originalProblem {
          Text(originalProblem).font(TypeStyle.caption).foregroundStyle(Ink.warning)
        } else {
          WorkingLabel(title: "Loading original")
        }
      }.task(id: showOriginal) {
        guard showOriginal, original == nil, let c = m.connection else { return }
        originalProblem = nil
        do { original = try await c.fetch("records/" + origin) } catch {
          if !Task.isCancelled { originalProblem = error.localizedDescription }
        }
      }
    }
    TextField(
      "Reply", text: Binding(get: { edited }, set: { m.localEdits[item.id] = $0 }),
      axis: .vertical
    ).lineLimit(6...22).padding().tile()
      .disabled(removing || saving)
    HStack(spacing: 16) {
      Button(saving ? "Saving…" : savedBody != nil && !changed ? "Saved" : "Save changes") {
        Task { await save() }
      }.buttonStyle(.glass).disabled(!changed || saving || removing)
      Button(copied ? "Copied" : "Copy draft") {
        UIPasteboard.general.string = edited
        copied = true
      }.frame(minHeight: Measure.hit).disabled(edited.isEmpty)
        .task(id: copied) {
          guard copied else { return }
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
          copied = false
        }
    }
  }

  private func save() async {
    guard let c = m.connection, !saving, !removing else { return }
    saving = true
    defer { saving = false }
    problem = nil
    let body = edited
    do {
      let data = try JSONEncoder().encode(["title": item.title, "body": body])
      let saved: Item = try await c.fetch("drafts/" + item.id, method: "PUT", json: data)
      guard m.connection?.address == c.address, m.connection?.token == c.token else { return }
      if m.localEdits[item.id] == body { m.localEdits.removeValue(forKey: item.id) }
      savedBody = saved.body
      if let index = m.drafts.firstIndex(where: { $0.id == item.id }) { m.drafts[index] = saved }
      onUpdate?(saved)
    } catch { problem = error.localizedDescription }
  }

  // Retry only the acknowledgement. A queued message must never reopen the composer.
  private func archive() async {
    guard queued, !saving else { return }
    guard let c = m.connection else {
      problem = "Reconnect the server to archive this draft."
      return
    }
    saving = true
    defer { saving = false }
    problem = nil
    do {
      let archived: Item = try await c.fetch("drafts/" + item.id + "/queued", method: "POST")
      guard m.connection?.address == c.address, m.connection?.token == c.token else { return }
      guard archived.id == item.id, archived.kind == "queued" else {
        throw Failure("The server didn’t confirm the archive.")
      }
      finishRemoval()
      UserDefaults.standard.removeObject(forKey: Self.archiveKey(item.id))
    } catch { problem = "Couldn’t archive this draft. " + error.localizedDescription }
  }

  private func remove() async {
    guard let c = m.connection, !removing, !saving, !queued else { return }
    removing = true
    defer { removing = false }
    problem = nil
    do {
      try await c.dismiss(item)
      guard m.connection?.address == c.address, m.connection?.token == c.token else { return }
      finishRemoval()
      if !draft, item.meta?.origin != nil { Task { await m.refresh() } }
    } catch { problem = error.localizedDescription }
  }

  private func finishRemoval() {
    m.localEdits.removeValue(forKey: item.id)
    if draft {
      ItemReminder.remove(draft: item.id)
      m.drafts.removeAll { $0.id == item.id }
    }
    if let onUpdate {
      dismiss()
      onUpdate(nil)
    } else if m.editing?.id == item.id {
      m.sheet = nil
    }
  }
}

private struct ModelDefaults: View {
  @Environment(Session.self) private var m
  @State private var saving = false
  @State private var issue: String?
  private let tasks = [
    ("chat", "Chat"), ("mail", "Mail drafts"), ("discovery", "Discovery"),
  ]

  var body: some View {
    Form {
      Section {
        if let catalogue = m.catalogue {
          ForEach(tasks, id: \.0) { key, title in
            Picker(
              title,
              selection: Binding(
                get: { catalogue.defaults[key] ?? "" },
                set: { id in
                  guard !saving, id != catalogue.defaults[key] else { return }
                  saving = true
                  Task { await save(key, id) }
                })
            ) {
              if catalogue.lookup(catalogue.defaults[key]) == nil {
                Text("Unavailable").tag(catalogue.defaults[key] ?? "")
              }
              ForEach(catalogue.models) { model in Text(model.name).tag(model.id) }
            }.disabled(saving)
          }
        } else if m.catalogueProblem == nil {
          WorkingLabel(title: "Loading models")
        }
        if let message = issue ?? m.catalogueProblem { Text(message).foregroundStyle(Ink.warning) }
        Button("Refresh models") {
          issue = nil
          Task { await m.loadModels() }
        }.disabled(saving)
      } header: {
        Text("Codex")
      } footer: {
        Text(
          "Codex can search the web in chat. Mail drafts use the email itself. Each chat remembers its model and reasoning level. New chats start with your last opening choice until you change this default."
        )
      }
    }.scrollContentBackground(.hidden).background(Ink.canvas).navigationTitle("Model defaults")
      if key == "chat" { m.setChatDefault() }
  }

  private func save(_ key: String, _ id: String) async {
    defer { saving = false }
    guard let c = m.connection else {
      issue = "Server disconnected."
      return
    }
    issue = nil
    do {
      let body = try JSONEncoder().encode(["model": id])
      let result: ModelCatalogue = try await c.fetch("models/" + key, method: "PUT", json: body)
      guard m.connection?.address == c.address, m.connection?.token == c.token else { return }
      m.catalogue = result
      m.catalogueProblem = nil
    } catch { issue = error.localizedDescription }
  }
}

struct SettingsView: View {
  @Environment(Session.self) private var m
  @State private var address = ""
  @State private var key = ""
  @State private var status: Status?
  @State private var problem: String?
  @State private var busy = false
  @State private var changing = false
  @State private var disconnect = false
  @State private var attempt: UUID?
  private var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    Form {
      if let connection = m.connection {
        Section("Bok") {
          NavigationLink("Accounts & automation") { SetupPreferences(connection: connection) }
          NavigationLink("Assistant, memory & contacts") { PersonalSettings() }
        }
      }
      Section("Health") {
        NavigationLink {
          HealthSettings()
        } label: {
          Label("Health & workouts", systemImage: "heart")
        }
      }
      Section("Connection") {
        if let c = m.connection {
          VStack(alignment: .leading, spacing: Measure.gap) {
            Text(URL(string: c.address)?.host ?? c.address).lineLimit(2)
            Group {
              if busy {
                WorkingLabel(title: "Connecting")
              } else if status != nil {
                Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(Ink.success)
              } else {
                Text("Unavailable").foregroundStyle(Ink.warning)
              }
            }.font(TypeStyle.detail)
          }
          Button(changing ? "Cancel change" : "Change server") {
            changing.toggle()
            address = ""
            key = ""
            problem = nil
          }.disabled(busy)
        }
        if m.connection == nil || changing {
          TextField("Server URL", text: $address).textInputAutocapitalization(.never)
            .autocorrectionDisabled().keyboardType(.URL).disabled(busy)
          SecureField("Access key", text: $key).textInputAutocapitalization(.never)
            .autocorrectionDisabled().disabled(busy)
          Button(busy ? "Connecting…" : "Connect") { attempt = UUID() }
            .disabled(busy || trimmedAddress.isEmpty || trimmedKey.isEmpty)
        }
        if let problem {
          Text(problem).foregroundStyle(Ink.warning).font(TypeStyle.caption)
          if m.connection != nil && !changing {
            Button("Try again") { attempt = UUID() }.disabled(busy)
          }
        }
      }
      if let status {
        Section("Models") {
          NavigationLink("Model defaults") { ModelDefaults() }
        }
        Section("Email drafts") { ReceiptsToggle() }
        Section("Sources") {
          if status.sources.isEmpty {
            Text("No sources synced yet.").foregroundStyle(Ink.secondary)
          }
          ForEach(status.sources, id: \.source) { source in
            VStack(alignment: .leading, spacing: 5) {
              LabeledContent(source.source, value: source.count.formatted())
              HStack {
                Text(source.status)
                Spacer()
                if let last = source.last, let time = LibraryGroup.date(last) {
                  Text("Last sync \(time.formatted(.relative(presentation: .named)))")
                } else {
                  Text("Never synced")
                }
              }.font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            }.padding(.vertical, 4)
          }
        }
      }
      if m.connection != nil {
        Button("Disconnect", role: .destructive) { disconnect = true }.disabled(busy)
          .confirmationDialog(
            "Disconnect this iPhone?", isPresented: $disconnect, titleVisibility: .visible
          ) {
            Button("Disconnect", role: .destructive) {
              do {
                if UserDefaults.standard.bool(forKey: "updatesEnabled") {
                  throw Failure("Turn off server alerts under Assistant before disconnecting.")
                }
                try Connection.forget()
                status = nil
                m.connection = nil
                m.resetAccount()
              } catch { problem = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
          } message: {
            Text("You’ll need the server address and access key to reconnect.")
          }
      }
    }.scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
      .task(id: attempt) {
        if changing || m.connection == nil {
          guard attempt != nil else { return }
          await connect(Connection(address: trimmedAddress, token: trimmedKey), save: true)
        } else if let c = m.connection {
          await connect(c, save: false)
        }
      }
  }

  private func connect(_ c: Connection, save: Bool) async {
    busy = true
    problem = nil
    defer { busy = false }
    do {
      let result: Status = try await c.fetch("status")
      try Task.checkCancellation()
      if save {
        if let previous=m.connection, previous != c, UserDefaults.standard.bool(forKey:"updatesEnabled") {
          throw Failure("Turn off server alerts before changing servers.")
        }
        try c.save()
        if let previous = m.connection, previous.token != c.token || previous.address != c.address {
          m.resetAccount()
        }
        m.connection = c
        key = ""
        changing = false
        m.sheet = nil
      }
      m.hasStudio = result.studio
      status = result
    } catch {
      if !Task.isCancelled { problem = error.localizedDescription }
    }
  }
}

struct Practice: View {
  @Environment(\.reducedMotion) private var reduce
  private var practice = PracticeWords()
  @State private var term = ""
  var body: some View {
    VStack(spacing: 32) {
      Spacer()
      if let word = practice.current {
        Text(word).font(.largeTitle.weight(.medium)).contentTransition(
          reduce ? .identity : .opacity)
        Text("Use it in a sentence.").foregroundStyle(.secondary)
        if practice.words.count > 1 {
          Button("Next word") { practice.next() }.buttonStyle(.glass)
            .sensoryFeedback(Feedback.selection, trigger: word)
        }
      } else {
        Text("Which word keeps slipping away?").font(.title2)
      }
      Spacer()
      HStack {
        TextField("Add a word", text: $term)
        Button("Add") {
          let word = term.trimmingCharacters(in: .whitespacesAndNewlines)
          practice.add(word)
          term = ""
        }.disabled(term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }.padding().glass()
    }.multilineTextAlignment(.center).padding(22)
  }
}

struct ReceiptsToggle: View {
  @Environment(Session.self) private var model
  @State private var enabled = false
  @State private var busy = true
  @State private var errorText = ""
  struct StateValue: Decodable { let enabled: Bool }
  var body: some View {
    Toggle(isOn: Binding(get: { enabled }, set: { value in Task { await update(value) } })) {
      HStack {
        Text("Draft “I received your email” replies")
        if busy { LoadingMark().controlSize(.small) }
      }
    }.disabled(busy || !errorText.isEmpty).tint(Ink.accent).task { await update(nil) }
    if errorText.isEmpty {
      Text(
        "Only when someone asks you to confirm that their email arrived. You review and send the draft in Mail."
      )
      .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
    } else {
      Text(errorText).font(TypeStyle.caption).foregroundStyle(Ink.warning)
      Button("Check again") { Task { await update(nil) } }.disabled(busy)
    }
  }
  func update(_ change: Bool?) async {
    guard let c = model.connection else { return }
    busy = true
    defer { busy = false }
    do {
      var query: [String: String] = [:]
      if let value = change { query["enabled"] = String(value) }
      let result: StateValue = try await c.fetch(
        "receipts", params: query, method: change == nil ? "GET" : "PUT")
      enabled = result.enabled
      errorText = ""
    } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
  }
}
