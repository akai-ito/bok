import SwiftUI

struct Sidebar: View {
  @Environment(Session.self) private var m
  @Environment(\.accessibilityReduceTransparency) private var solid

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
              Text(area.rawValue).font(.title3.weight(.medium)).tracking(-0.35)
              Spacer()
            }.frame(minHeight: 54).contentShape(Rectangle())
          }.accessibilityLabel(area.rawValue).accessibilityAddTraits(
            m.area == area ? .isSelected : [])
        }
        Color.clear.frame(height: 22)
        if m.recent.isEmpty {
          if m.connection == nil {
            Text("Connect in Settings to see your chats.").foregroundStyle(Ink.secondary)
          } else if let warning = m.warning {
            Text(warning).font(.callout).foregroundStyle(.orange)
            Button("Try again") {
              m.warning = nil
              Task { await m.refresh() }
            }.frame(minHeight: 44)
          } else if m.lastRefresh == .distantPast {
            ProgressView("Loading chats…").controlSize(.small)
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
                if current { Image(systemName: "checkmark").glyph(14).foregroundStyle(sea) }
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
        colors: [Color(0x202021).opacity(solid ? 1 : 0.91), .black.opacity(solid ? 1 : 0.71)],
        startPoint: .leading, endPoint: .trailing
      ).ignoresSafeArea()
    }
    .accessibilityAction(.escape) { m.menu = false }
  }
}

struct Tools: View {
  @Environment(Session.self) private var m
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        VStack(spacing: 0) {
          entry(.train, "sparkles", sea)
          separator
          entry(.saved, "bookmark", Ink.primary)
        }.tile()
        VStack(spacing: 0) {
          entry(.draft, "square.and.pencil", sea, count: m.drafts.count)
          separator
          entry(.mail, "envelope", Ink.primary)
          separator
          entry(.message, "bubble.left.and.bubble.right", Ink.primary)
        }.tile()
        VStack(spacing: 0) {
          entry(.words, "textformat.abc", Ink.primary)
          separator
          entry(.usage, "chart.bar", Ink.primary)
          separator
          entry(.settings, "gearshape", Ink.secondary)
        }.tile()
      }.padding(.horizontal, 18).padding(.top, 76).padding(.bottom, 102)
    }
  }

  private var separator: some View { Divider().padding(.leading, 56) }

  private func entry(_ page: Sheet, _ symbol: String, _ tint: Color, count: Int = 0) -> some View {
    Button {
      m.sheet = page
    } label: {
      HStack(spacing: 14) {
        Image(systemName: symbol).glyph(18).foregroundStyle(tint).frame(width: 24)
        Text(page.title).font(.body.weight(.medium)).tracking(-0.2)
        Spacer(minLength: 0)
        if count > 0 {
          Text("\(count)").monospacedDigit().foregroundStyle(sea)
        }
        Image(systemName: "chevron.right").glyph(12).foregroundStyle(Ink.secondary)
      }.multilineTextAlignment(.leading).padding(.horizontal, 18).padding(.vertical, 8)
        .frame(minHeight: 56).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(page.title)
      .accessibilityValue(count > 0 ? "\(count) to review" : "")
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
        case .train: DiscoveriesPage()
        case .finding:
          if let item = m.featured { FindingPage(item: item) }
        case .workout: Training()
        case .draft:
          if let target = m.editing {
            ItemPage(item: target)
          } else {
            IndexPage(page: page)
          }
        case .words: Practice()
        default: IndexPage(page: page)
        }
      }.background(.black).navigationTitle(page.title).navigationBarTitleDisplayMode(.inline)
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

private struct LibraryGroup: Identifiable {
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
    ("", "All"), ("chat", "Chats"), ("saved", "Saved"), ("mail", "Mail"),
    ("message", "Messages"), ("event", "Plans"), ("discovery", "Discoveries"),
  ]
  @State private var rows: [Item] = []
  @State private var sections: [LibraryGroup] = []
  @State private var problem: String?
  @State private var loading = true
  @State private var loaded = false
  @FocusState private var searchFocused: Bool
  @State private var nextOffset: Int?
  @State private var requestID = UUID()
  private let batch = 30

  private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var prompt: String {
    switch page {
    case .search: "Chats, messages, mail or saved items"
    case .attach: "Find mail, plans or saved items"
    default: "Search " + page.title.lowercased()
    }
  }

  var body: some View {
    List {
      if m.connection == nil {
        Section {
          Text(
            "Connect a server to see \(page == .attach ? "attachments" : page.title.lowercased())."
          )
          .foregroundStyle(Ink.secondary)
          NavigationLink("Settings") { SettingsView().navigationTitle("Settings") }
        }
      } else {
        if page == .search {
          ScrollView(.horizontal) {
            HStack(spacing: 8) {
              ForEach(sources, id: \.0) { value, name in
                Button {
                  scope = value
                } label: {
                  Text(name).font(.subheadline.weight(.medium))
                    .foregroundStyle(value == scope ? Color.black : Ink.primary)
                    .padding(.horizontal, 15)
                    .frame(minHeight: 34)
                    .background(
                      value == scope ? Ink.primary : Color.white.opacity(0.08), in: Capsule()
                    )
                    .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("Scope " + name)
                  .accessibilityAddTraits(scope == value ? .isSelected : [])
              }
            }
          }.scrollIndicators(.hidden).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 0))
            .listRowBackground(Color.black)
            .sensoryFeedback(.selection, trigger: scope)
        }
        if let problem {
          VStack(alignment: .leading, spacing: 8) {
            Text(problem).foregroundStyle(.orange).font(.callout)
            Button("Try again") { Task { await load(offset: nextOffset ?? 0) } }
              .buttonStyle(.glass).disabled(loading)
          }
        }
        if page == .attach && !rows.isEmpty {
          Text("Tap an item to add it to your question.").font(.subheadline)
            .foregroundStyle(Ink.secondary).listRowSeparator(.hidden)
        }
        if requested == requestKey {
          ForEach(sections) { group in
            Section(group.title) {
              ForEach(group.items) { item in
                result(item)
              }
            }.textCase(nil)
          }
        }
        if loading || requested != requestKey {
          HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text(term.isEmpty ? "Loading…" : "Searching…").foregroundStyle(Ink.secondary)
          }.font(.callout).listRowSeparator(.hidden)
        } else if let nextOffset, problem == nil {
          Button("Show more") { Task { await load(offset: nextOffset) } }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
      }
    }
    .listStyle(.plain).scrollContentBackground(.hidden)
    .overlay {
      if m.connection != nil && !loading && requested == requestKey && rows.isEmpty
        && problem == nil
        && nextOffset == nil
      {
        ContentUnavailableView(
          term.isEmpty ? emptyTitle : "No matches",
          systemImage: term.isEmpty && page == .draft ? "checkmark.circle" : "magnifyingglass",
          description: term.isEmpty ? nil : Text("Try a name or a few words from the original."))
      }
    }
    .searchable(text: $query, prompt: prompt)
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
      if page == .draft && term.isEmpty && !m.drafts.isEmpty {
        replace(Array(m.drafts.prefix(batch)))
      }
      await load(offset: 0)
    }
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
        m.draftFor = nil
        m.attachment = item
        m.sheet = nil
        m.composerFocused = true
      } label: {
        HStack(spacing: 12) {
          LibraryRow(item: item)
          Image(systemName: "plus.circle").glyph(21).foregroundStyle(sea)
        }.contentShape(Rectangle())
      }.accessibilityHint("Adds this item to your question")
    } else if item.kind == "chat" {
      Button {
        Task { await m.open(item) }
      } label: {
        LibraryRow(item: item)
      }.accessibilityIdentifier("Chat result")
    } else if item.kind == "discovery" {
      NavigationLink {
        FindingPage(item: item)
      } label: {
        LibraryRow(item: item)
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
        LibraryRow(item: item)
      }
    }
  }

  private func replace(_ items: [Item]) {
    rows = items
    sections = LibraryGroup.sections(items)
  }

  private func load(offset: Int) async {
    guard let connection = m.connection else { return }
    let key = UUID()
    let search = term
    let queryKey = requestKey
    requestID = key
    loading = true
    problem = nil
    if offset == 0 { nextOffset = nil }
    defer { if key == requestID { loading = false } }
    do {
      let result: [Item] = try await connection.fetch(
        "search",
        params: [
          "q": search, "kind": page == .search ? scope : page.rawValue,
          "offset": "\(offset)", "limit": "\(batch)",
        ])
      guard !Task.isCancelled, key == requestID, requestKey == queryKey,
        m.connection?.token == connection.token, m.connection?.address == connection.address
      else { return }
      var items = offset == 0 ? [] : rows
      var seen = Set(items.map(\.id))
      for item in result where seen.insert(item.id).inserted {
        if page == .attach
          && (item.meta?.restricted == true
            || ["chat", "message", "draft", "queued"].contains(item.kind))
        {
          continue
        }
        items.append(item)
      }
      replace(items)
      nextOffset = result.count == batch ? offset + result.count : nil
      requested = queryKey
      loaded = true
    } catch {
      if key == requestID && !Task.isCancelled && requestKey == queryKey {
        if queryKey != requested { replace([]) }
        requested = queryKey
        problem = error.localizedDescription
      }
    }
  }
}

private struct LibraryRow: View {
  let item: Item
  private var source: String {
    if let publisher = item.meta?.publisher, !publisher.isEmpty { return publisher }
    if let name = item.meta?.name, !name.isEmpty { return item.source + " · " + name }
    return item.source
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(alignment: .firstTextBaseline) {
        Text(source).lineLimit(1)
        Spacer(minLength: 8)
        if let date = LibraryGroup.date(item.date) {
          Text(date, format: .dateTime.month(.abbreviated).day())
          if item.date.count > 10 { Text(date, style: .time) }
        }
      }.font(.caption).foregroundStyle(Ink.secondary)
      Text(item.title).font(.body.weight(.medium)).lineLimit(2)
      if !item.body.isEmpty {
        Text(
          String(item.body.prefix(190)).replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "^#{1,6} +", with: "", options: .regularExpression)
        )
        .lineLimit(2).foregroundStyle(Ink.secondary).font(.subheadline)
      }
    }.multilineTextAlignment(.leading).padding(.vertical, 6)
      .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
  }
}

struct ItemPage: View {
  @Environment(Session.self) private var m
  @Environment(\.dismiss) private var dismiss
  let item: Item
  var onUpdate: ((Item?) -> Void)? = nil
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
  @State private var leaveTemporary = false

  private var draft: Bool { item.kind == "draft" }
  private var edited: String { m.localEdits[item.id] ?? savedBody ?? item.body }
  private var changed: Bool { edited != (savedBody ?? item.body) }
  private var removeTitle: String { draft ? "Dismiss draft" : "Remove from Saved" }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Text(item.meta?.publisher ?? item.source)
          if let date = LibraryGroup.date(item.date) {
            Text("·")
            Text(date, style: .date)
            if item.date.count > 10 { Text(date, style: .time) }
          }
        }.font(.subheadline).foregroundStyle(Ink.secondary)
        Text(item.title).font(.title2.weight(.medium)).tracking(-0.45)
        if let reason = item.meta?.reason, !reason.isEmpty {
          Text(reason).font(.subheadline).foregroundStyle(Ink.secondary)
        }
        if draft {
          NativeLinks(item: item, edited: edited).disabled(saving || removing)
          draftEditor
        } else {
          reading
        }
        if !related.isEmpty {
          DisclosureGroup("Upcoming with this sender") {
            ForEach(related) { event in
              CalendarLink(item: event) {
                VStack(alignment: .leading, spacing: 4) {
                  Text(event.title).font(.headline)
                  Text(String(event.date.prefix(10)) + " · " + event.body).font(.footnote)
                    .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 9)
              }
            }
          }
        }
        if let problem { Text(problem).foregroundStyle(.orange).font(.footnote) }
        if draft || item.kind == "saved" {
          Divider()
          Button(removing ? "Removing…" : removeTitle, role: .destructive) { confirming = true }
            .frame(minHeight: 44).disabled(removing || saving)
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
    .background(.black).scrollDismissesKeyboard(.interactively)
    .task(id: item.id) {
      if ["mail", "draft"].contains(item.kind), let c = m.connection, item.meta?.address != nil {
        do { related = try await c.fetch("related/" + item.id) } catch {
          if !Task.isCancelled {
            problem = "Upcoming events unavailable. " + error.localizedDescription
          }
        }
      }
    }
  }

  @ViewBuilder private var reading: some View {
    if item.kind != "message" && item.meta?.restricted != true {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) { actions }
        VStack(alignment: .leading, spacing: 10) { actions }
      }.buttonStyle(.glass).controlSize(.large)
      if item.kind == "mail" && item.meta?.complete != true {
        Text("Only a preview is available. Open the original in Mail to reply.")
          .font(.footnote).foregroundStyle(Ink.secondary)
      }
    }
    Text(item.body).lineSpacing(4).textSelection(.enabled)
    if let why = item.meta?.why, !why.isEmpty {
      DisclosureGroup("Why this?") {
        Text(why).font(.callout).foregroundStyle(Ink.secondary).padding(.top, 8)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    if let link = item.meta?.link, let url = URL(string: link), url.scheme == "https",
      let host = url.host
    {
      Link(destination: url) {
        Label(item.meta?.publisher ?? host, systemImage: "arrow.up.right")
          .frame(minHeight: 44).foregroundStyle(sea)
      }
    }
    NativeLinks(item: item, edited: edited)
  }

  @ViewBuilder private var actions: some View {
    Button("Ask about this") { m.ask(about: item) }
    if item.kind == "mail", item.meta?.complete == true {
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
          Text(original.body).font(.subheadline).lineSpacing(3).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        } else if let originalProblem {
          Text(originalProblem).font(.footnote).foregroundStyle(.orange)
        } else {
          ProgressView()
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
      .disabled(removing)
    HStack(spacing: 16) {
      Button(saving ? "Saving…" : savedBody != nil && !changed ? "Saved" : "Save changes") {
        Task { await save() }
      }.buttonStyle(.glass).disabled(!changed || saving || removing)
      Button(copied ? "Copied" : "Copy draft") {
        UIPasteboard.general.string = edited
        copied = true
      }.frame(minHeight: 44).disabled(edited.isEmpty)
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

  private func remove() async {
    guard let c = m.connection, !removing, !saving else { return }
    removing = true
    defer { removing = false }
    problem = nil
    do {
      try await c.dismiss(item)
      guard m.connection?.address == c.address, m.connection?.token == c.token else { return }
      m.localEdits.removeValue(forKey: item.id)
      if draft {
        DraftReminder.remove(item.id)
        m.drafts.removeAll { $0.id == item.id }
      }
      if let onUpdate {
        dismiss()
        onUpdate(nil)
      } else if m.editing?.id == item.id {
        m.sheet = nil
      }
      if !draft, item.meta?.origin != nil { Task { await m.refresh() } }
    } catch { problem = error.localizedDescription }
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
      Section("Connection") {
        if let c = m.connection {
          LabeledContent {
            if busy {
              ProgressView().controlSize(.small)
            } else if status != nil {
              Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(sea)
            } else {
              Text("Unavailable").foregroundStyle(.orange)
            }
          } label: {
            Text(URL(string: c.address)?.host ?? c.address).lineLimit(2)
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
          Text(problem).foregroundStyle(.orange).font(.footnote)
          if m.connection != nil && !changing {
            Button("Try again") { attempt = UUID() }.disabled(busy)
          }
        }
      }
      if let status {
        Section("Routine replies") { ReceiptsToggle() }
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
                if let time = LibraryGroup.date(source.last) {
                  Text(time.formatted(.relative(presentation: .named)))
                }
              }.font(.footnote).foregroundStyle(Ink.secondary)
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
              Connection.forget()
              m.connection = nil
              m.resetAccount()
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
        try c.save()
        if m.connection?.token != c.token || m.connection?.address != c.address { m.resetAccount() }
        m.connection = c
        key = ""
        changing = false
        m.sheet = nil
        Task { await m.refresh() }
      }
      m.hasStudio = result.studio
      status = result
    } catch {
      if !Task.isCancelled { problem = error.localizedDescription }
    }
  }
}

struct Practice: View {
  @AppStorage("practice") private var terms = ""
  @State private var term = ""
  @State private var index = 0
  var words: [String] { terms.split(separator: "\n").map(String.init) }
  var body: some View {
    VStack(spacing: 32) {
      Spacer()
      if !words.isEmpty {
        Text(words[index % words.count]).font(.largeTitle.weight(.medium)).contentTransition(
          .numericText())
        Text("Use it in a sentence.").foregroundStyle(.secondary)
        if words.count > 1 {
          Button("Next word") { withAnimation { index += 1 } }.buttonStyle(.glass)
        }
      } else {
        Text("Which word keeps slipping away?").font(.title2)
      }
      Spacer()
      HStack {
        TextField("Add a word", text: $term)
        Button("Add") {
          let word = term.trimmingCharacters(in: .whitespacesAndNewlines)
          if let existing = words.firstIndex(where: {
            $0.localizedCaseInsensitiveCompare(word) == .orderedSame
          }) {
            index = existing
          } else {
            index = words.count
            terms += word + "\n"
          }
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
        Text("Draft receipt confirmations")
        if busy { ProgressView().controlSize(.small) }
      }
    }.disabled(busy || !errorText.isEmpty).tint(sea).task { await update(nil) }
    if errorText.isEmpty {
      Text(
        "For new emails asking only for confirmation of receipt. You review each draft and send it in Mail."
      )
      .font(.footnote).foregroundStyle(Ink.secondary)
    } else {
      Text(errorText).font(.footnote).foregroundStyle(.orange)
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
