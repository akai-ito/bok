import SwiftUI

struct Sidebar: View {
  @Environment(Session.self) var m
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          ForEach(Area.allCases) { area in
            Button {
              m.area = area
              m.menu = false
            } label: {
              Label(area.rawValue, systemImage: area.symbol).font(.title3.weight(.medium))
            }
          }
          Text("Chats").font(.subheadline.weight(.medium)).padding(.top, 25)
          if m.recent.isEmpty {
            Text("Your saved chats will appear here.").foregroundStyle(Ink.secondary)
          }
          ForEach(m.recent) { item in
            Button {
              Task { await m.open(item) }
            } label: {
              Text(item.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 35)
      }
      HStack {
        Button("New", systemImage: "square.and.pencil") { m.clear() }.buttonStyle(.glassProminent)
          .tint(.blue).controlSize(.large)
        Spacer()
        HStack(spacing: 8) {
          Button {
            m.sheet = .search
          } label: {
            Image(systemName: "magnifyingglass").frame(width: 44, height: 44)
          }.accessibilityLabel("Search")
          Button {
            m.sheet = .settings
          } label: {
            Image(systemName: "gearshape").frame(width: 44, height: 44)
          }.accessibilityLabel("Settings")
        }.padding(.horizontal, 6).glass(24)
      }
    }.padding(.horizontal, 28).padding(.bottom, 10)
      .background(
        LinearGradient(
          colors: [Color(0x202021).opacity(0.91), .black.opacity(0.63)], startPoint: .leading,
          endPoint: .trailing
        ).ignoresSafeArea().onTapGesture { m.menu = false }
      )
      .simultaneousGesture(
        DragGesture(minimumDistance: 25).onEnded { v in
          if v.translation.width < -45 { m.menu = false }
        }
      )
      .accessibilityAction(.escape) { m.menu = false }
      .task { await m.refresh() }
  }
}
struct Tools: View {
  @Environment(Session.self) var m
  let tools: [(Sheet, String, Color)] = [
    (.search, "magnifyingglass", .white), (.saved, "bookmark", .orange),
    (.mail, "envelope", .blue), (.draft, "square.and.pencil", sea),
    (.message, "bubble.left.and.bubble.right", .green), (.train, "sparkles", .indigo),
    (.workout, "dumbbell", .cyan), (.words, "textformat.abc", .pink), (.usage, "chart.bar", sea),
    (.settings, "gearshape", .gray),
  ]
  var body: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
        ForEach(tools, id: \.0) { page, symbol, color in
          Button {
            m.sheet = page
          } label: {
            VStack(alignment: .leading, spacing: 26) {
              Text(page.title).font(.body.weight(.medium))
              Image(systemName: symbol).glyph(20).foregroundStyle(color)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(18).tile()
          }.accessibilityLabel(page.title)
        }
      }.padding(.horizontal, 18).padding(.top, 72).padding(.bottom, 96)
    }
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
        case .train: ScrollView { AnswerSurface().padding(22) }
        case .workout: Training()
        case .draft:
          if let target = m.editing {
            ItemPage(item: target).onDisappear { m.editing = nil }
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
struct IndexPage: View {
  @Environment(Session.self) var m
  let page: Sheet
  @State private var query = ""
  @State private var rows: [Item] = []
  @State private var problem: String?
  @State private var loading = true
  @State private var more = false
  @State private var nextOffset = 0
  var body: some View {
    List {
      if let problem { Text(problem).foregroundStyle(.orange) }
      ForEach(rows) { item in
        if item.kind == "chat" {
          Button {
            Task { await m.open(item) }
          } label: {
            row(item)
          }
        } else if page == .attach {
          Button {
            m.draftFor = nil
            m.attachment = item
            m.sheet = nil
            m.composerFocused = true
          } label: {
            row(item)
          }
        } else {
          NavigationLink {
            ItemPage(item: item)
          } label: {
            row(item)
          }
        }
      }
      if more { Button("Load more") { Task { await load(offset: nextOffset) } } }
    }.listStyle(.plain).scrollContentBackground(.hidden)
      .overlay {
        if loading {
          ProgressView()
        } else if !more && rows.isEmpty && problem == nil {
          ContentUnavailableView(
            query.isEmpty ? "Nothing here yet" : "No matches", systemImage: "magnifyingglass")
        }
      }
      .searchable(
        text: $query,
        prompt: page == .search
          ? "Chats, messages and saved items" : "Search " + page.title.lowercased()
      )
      .task(id: query) {
        do {
          try await Task.sleep(for: .milliseconds(200))
          await load(offset: 0)
        } catch {}
      }
  }
  func row(_ item: Item) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(item.source)
        Spacer()
        Text(item.date.prefix(10))
      }.font(.caption).foregroundStyle(Ink.secondary)
      Text(item.title).font(.body.weight(.medium)).lineLimit(2)
      Text(item.body).lineLimit(2).foregroundStyle(.secondary).font(.subheadline)
    }.multilineTextAlignment(.leading).padding(.vertical, 6)
  }
  func load(offset: Int) async {
    defer { loading = false }
    guard let c = m.connection else {
      problem = "Connect a server in Settings."
      return
    }
    do {
      let kind = page == .search || page == .attach ? "" : page.rawValue
      let result: [Item] = try await c.fetch(
        "search", params: ["q": query, "kind": kind, "offset": "\(offset)"])
      guard !Task.isCancelled else { return }
      let visible = result.filter {
        page != .attach || !["message", "chat"].contains($0.kind) && $0.meta?.restricted != true
      }
      if offset == 0 { rows = visible } else { rows += visible }
      nextOffset = offset + result.count
      more = result.count == 50
      problem = nil
    } catch { if !Task.isCancelled { problem = error.localizedDescription } }
  }
}
struct ItemPage: View {
  @Environment(Session.self) var m
  let item: Item
  @State private var edited = ""
  @State private var note = ""
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 17) {
        Text(item.source + " · " + item.date.prefix(10)).foregroundStyle(Ink.secondary)
        Text(item.title).font(.title2.weight(.medium))
        NativeLinks(item: item, edited: edited)
        if item.kind == "draft" {
          TextField("Reply", text: $edited, axis: .vertical).lineLimit(6...22)
            .padding().tile().onAppear { edited = item.body }
          Button("Save changes") { save() }.buttonStyle(.glass)
          Button("Copy draft") {
            UIPasteboard.general.string = edited
            note = "Copied"
          }
          Text("Only you can send this.").foregroundStyle(.secondary)
        } else {
          Text(item.body).lineSpacing(4).textSelection(.enabled)
          if item.kind != "message" && item.meta?.restricted != true {
            Button("Ask about this") { m.ask(about: item) }.buttonStyle(.glass)
            if item.kind == "mail" {
              if item.meta?.complete == true {
                Button("Prepare a reply") { m.ask(about: item, draft: true) }.buttonStyle(.glass)
              } else {
                Text("Only a preview is available. Open the original in Mail to reply.").font(
                  .footnote
                ).foregroundStyle(.secondary)
              }
            }
          }
        }
        if ["saved", "draft"].contains(item.kind) {
          Button(item.kind == "draft" ? "Dismiss draft" : "Remove from Saved", role: .destructive) {
            Task {
              do {
                try await m.connection?.dismiss(item)
                DraftReminder.remove(item.id)
                await m.refresh()
                m.sheet = nil
              } catch { note = error.localizedDescription }
            }
          }
        }
        Text(note).font(.footnote)
      }.frame(maxWidth: .infinity, alignment: .leading).padding(21)
    }.background(.black)
  }
  func save() {
    Task {
      do {
        guard let c = m.connection else { return }
        let data = try JSONEncoder().encode(["title": item.title, "body": edited])
        let _: Item = try await c.fetch("drafts/" + item.id, method: "PUT", json: data)
        note = "Saved"
        await m.refresh()
      } catch { note = error.localizedDescription }
    }
  }
}
struct SettingsView: View {
  @Environment(Session.self) var m
  @State var address = ""
  @State var key = ""
  @State var status: Status?
  @State var note = ""
  var body: some View {
    @Bindable var m = m
    Form {
      Section("Connection") {
        TextField("Server URL", text: $address).textInputAutocapitalization(.never)
          .autocorrectionDisabled().keyboardType(.URL)
        SecureField("Access key", text: $key).textInputAutocapitalization(.never)
        Button("Connect") {
          Task { await connect(Connection(address: address, token: key), save: true) }
        }
        if !note.isEmpty { Text(note).font(.footnote) }
      }
      Section("Answer with") {
        Picker("Model", selection: $m.mode) {
          Text("Codex").tag("codex")
          Text("Codex with search").tag("web")
          if status?.studio == true {
            Text("Automatic").tag("auto")
            Text("Studio").tag("studio")
          }
        }
        Text(
          "Automatic asks the local decision model to choose between Studio, Codex and web search."
        ).font(.footnote).foregroundStyle(.secondary)
      }
      if let status {
        Section("Sources") {
          if status.sources.isEmpty { Text("No sources synced yet.") }
          ForEach(status.sources, id: \.source) { s in
            LabeledContent(s.source, value: "\(s.count) · \(s.status)")
          }
        }
        Button("Disconnect", role: .destructive) {
          Connection.forget()
          m.connection = nil
          m.recent = []
          m.drafts = []
          m.clear()
        }
      }
    }.scrollContentBackground(.hidden)
      .task {
        if let c = m.connection {
          address = c.address
          key = c.token
          await connect(c, save: false)
        }
      }
  }
  func connect(_ c: Connection, save: Bool) async {
    do {
      let result: Status = try await c.fetch("status")
      if save {
        try c.save()
        m.connection = c
        m.clear()
        await m.refresh()
      }
      status = result
      note = "Connected"
    } catch { note = error.localizedDescription }
  }
}
struct Practice: View {
  @AppStorage("practice") private var terms = ""
  @State private var adding = false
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
        Button("Next word") { withAnimation { index += 1 } }.buttonStyle(.glass)
      } else {
        Text("Which word keeps slipping away?").font(.title2)
      }
      Spacer()
      HStack {
        TextField("Add a word", text: $term)
        Button("Add") {
          terms += term + "\n"
          index = words.count - 1
          term = ""
        }.disabled(term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }.padding().glass()
    }.multilineTextAlignment(.center).padding(22)
  }
}
