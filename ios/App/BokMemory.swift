import ParallaxLogic
import SwiftUI

struct PageSummary: Identifiable, Decodable, Sendable {
  let id, title, preview: String
  let selected, imported: Bool?
  let folder: String?

  var section: String {
    let name = (folder ?? "").replacingOccurrences(of: "-", with: " ")
      .replacingOccurrences(of: "_", with: " ")
    return name.isEmpty ? "General" : name.capitalized
  }

  var journal: Bool { section == "Journal" || section == "Journals" }

  func matches(_ query: String) -> Bool {
    query.isEmpty || title.localizedCaseInsensitiveContains(query)
      || preview.localizedCaseInsensitiveContains(query)
  }
}

struct NotebookSection: View {
  let connection: Connection
  @State private var archive: [PageSummary]?
  @State private var problem: String?

  var body: some View {
    Section {
      if let problem {
        Text(problem).foregroundStyle(Ink.warning)
        Button("Check for pages again") { Task { await check() } }
      } else if let archive, !archive.isEmpty {
        LabeledContent("Imported", value: "\(archive.filter { $0.imported == true }.count) of \(archive.count) pages")
        NavigationLink("Choose pages to import") {
          MemoryImport(connection: connection, pages: archive, didImport: check)
        }
      } else if archive == nil {
        WorkingLabel(title: "Checking for pages")
      }
      NavigationLink("My memory pages") { MemoryPages(connection: connection) }
    } header: {
      Text("Notebook")
    } footer: {
      if let archive, !archive.isEmpty {
        Text(
          "Your Bok server has a private archive prepared for import. Choose what to copy into your notebook. Open My memory pages to read and edit saved notes."
        )
      } else {
        Text("Review and edit the pages Bok keeps for context.")
      }
    }
    .task { await check() }
  }

  private func check() async {
    problem = nil
    do {
      archive = try await connection.fetch("memory")
    } catch { if !Task.isCancelled { problem = error.localizedDescription } }
  }
}

private struct MemoryImport: View {
  let connection: Connection
  let pages: [PageSummary]
  @State private var chosen: Set<String>
  @State private var busy = false
  @State private var problem: String?
  @State private var query = ""
  @State private var count: Int?
  @State private var confirming = false
  @Environment(\.dismiss) private var dismiss

  let didImport: () async -> Void

  init(connection: Connection, pages: [PageSummary], didImport: @escaping () async -> Void) {
    self.didImport = didImport
    self.connection = connection
    self.pages = pages
    _chosen = State(
      initialValue: Set(pages.filter { $0.selected == true && $0.imported != true }.map(\.id)))
  }

  var body: some View {
    List {
      if let problem { Text(problem).foregroundStyle(Ink.warning) }
      if busy {
        WorkingLabel(title: "Importing pages")
      } else {
        Section {
          Button("Select all available pages") {
            chosen = Set(pages.filter { $0.imported != true }.map(\.id))
          }
          Button("Clear selection") { chosen.removeAll() }
        } footer: {
          Text(
            "These pages come from the private archive on your Bok server. After selecting pages, tap Import selected and confirm to copy them. Existing notebook pages stay as they are."
          )
        }
        ForEach(pages.filter { $0.matches(query) }) { page in
          VStack(alignment: .leading, spacing: Measure.gap) {
            if page.imported == true {
              Label(LibraryMarkdown.preview(page.title), systemImage: "checkmark.circle.fill")
                .foregroundStyle(Ink.secondary)
              Text("Already imported").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            } else {
              Toggle(
                isOn: Binding(
                  get: { chosen.contains(page.id) },
                  set: { selected in
                    if selected { chosen.insert(page.id) } else { chosen.remove(page.id) }
                  })
              ) { Text(LibraryMarkdown.preview(page.title)).font(TypeStyle.label) }.tint(Ink.success)
            }
            if !page.preview.isEmpty {
              DisclosureGroup("Preview") {
                SelectablePassage(AttributedString(LibraryMarkdown.preview(page.preview)),
                                  style: .subheadline, color: Ink.secondary)
              }
            }
          }
        }
      }
    }
    .scrollContentBackground(.hidden).readingPage()
    .navigationTitle("Import memory")
    .searchable(text: $query, prompt: "Titles and previews")
    .safeAreaInset(edge: .bottom) {
      if !busy, !chosen.isEmpty {
        Button {
          confirming = true
        } label: {
          ContinueLabel("Import selected (\(chosen.count))")
        }
        .padding(.horizontal, Measure.gutter).padding(.vertical, Measure.inset)
        .readingPage()
        .confirmationDialog(
          "Import \(chosen.count) selected pages into Bok now?", isPresented: $confirming,
          titleVisibility: .visible
        ) {
          Button("Import now") { Task { await save() } }
          Button("Cancel", role: .cancel) {}
        }
      }
    }
    .alert(
      "Import complete",
      isPresented: Binding(get: { count != nil }, set: { if !$0 { count = nil } }),
      presenting: count
    ) { _ in
      Button("Done") { dismiss() }
    } message: { count in
      Text(
        count == 1 ? "Added one page to your notebook." : "Added \(count) pages to your notebook.")
    }
  }

  private struct Imported: Decodable, Sendable { let count: Int }
  private func save() async {
    busy = true
    problem = nil
    defer { busy = false }
    do {
      let result: Imported = try await connection.fetch(
        "memory", method: "PUT", json: JSONEncoder().encode(["ids": chosen.sorted()]))
      await didImport()
      count = result.count
    } catch { problem = error.localizedDescription }
  }
}

struct MemoryPages: View {
  let connection: Connection
  @State private var pages = [PageSummary]()
  @State private var busy = true
  @State private var problem: String?
  @State private var query = ""
  @State private var showJournal = false
  @State private var request = UUID()
  @State private var displayedTerm: String?
  private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    let folders = Dictionary(grouping: pages.filter { !$0.journal }, by: \.section)
    let names = folders.keys.sorted()
    let journal = Array(pages.filter(\.journal).reversed())
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if let problem {
            Text(problem).foregroundStyle(Ink.warning)
            Button("Try again") { Task { await load() } }.frame(minHeight: Measure.hit)
          } else if busy && displayedTerm != term {
            LoadingRows(term.isEmpty ? "Opening notebook" : "Searching pages")
          } else if pages.isEmpty {
            if term.isEmpty {
              ContentUnavailableView("No memory pages yet", systemImage: "book.closed")
            } else {
              ContentUnavailableView.search(text: term)
            }
          } else {
            ForEach(names, id: \.self) { folder in
              let group = folders[folder] ?? []
              heading(folder, count: group.count).id(folder)
              rows(group)
            }
            if !journal.isEmpty {
              if term.isEmpty {
                Button {
                  showJournal.toggle()
                } label: {
                  heading("Journal archive", count: journal.count, expanded: showJournal)
                }
                .buttonStyle(.plain)
                .accessibilityValue(showJournal ? "Expanded" : "Collapsed")
                .id("archive")
              } else {
                heading("Journal archive", count: journal.count)
              }
              if !term.isEmpty || showJournal { rows(journal) }
            }
          }
        }
        .padding(.horizontal, Measure.gutter)
        .padding(.bottom, Measure.gutter)
      }
      .toolbar {
        if term.isEmpty && displayedTerm == term && !pages.isEmpty && problem == nil {
          ToolbarItem(placement: .topBarTrailing) {
            Menu {
              ForEach(names, id: \.self) { folder in
                Button(folder) { reader.scrollTo(folder, anchor: .top) }
              }
              if !journal.isEmpty {
                Button("Journal archive") {
                  showJournal = true
                  reader.scrollTo("archive", anchor: .top)
                }
              }
            } label: {
              Label("Jump to section", systemImage: "list.bullet")
            }
          }
        }
      }
    }
    .readingPage()
    .navigationTitle("Notebook")
    .searchable(text: $query, prompt: "Search all pages and journal entries")
    .scrollDismissesKeyboard(.interactively)
    .refreshable { await load() }
    .task(id: term) { await load(debounce: !term.isEmpty) }
  }

  private func heading(_ title: String, count: Int, expanded: Bool? = nil) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Measure.gap) {
      Text(title).font(TypeStyle.caption.weight(.semibold)).tracking(1.1)
        .textCase(.uppercase).foregroundStyle(Ink.Figure.highlight)
      Text(count.formatted()).font(TypeStyle.caption.monospacedDigit()).foregroundStyle(Ink.secondary)
      if let expanded {
        Spacer()
        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(TypeStyle.caption)
          .foregroundStyle(Ink.secondary).accessibilityHidden(true)
      }
    }
    .padding(.top, Measure.inset)
    .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
  }

  private func rows(_ group: [PageSummary]) -> some View {
    ForEach(group) { page in
      NavigationLink {
        MemoryPage(connection: connection, id: page.id)
      } label: {
        NotebookCard(page: page, term: term)
      }.buttonStyle(ReadingPress()).padding(.bottom, Measure.gap)
    }
  }

  private func load(debounce: Bool = false) async {
    let key = UUID()
    let search = term
    request = key
    problem = nil
    busy = true
    defer { if request == key { busy = false } }
    do {
      if debounce { try await Task.sleep(for: .milliseconds(160)) }
      let matches: [PageSummary] = try await connection.fetch("memory/pages", params: ["q": search])
      if !Task.isCancelled && key == request && term == search {
        pages = matches
        displayedTerm = search
      }
    } catch {
      if !Task.isCancelled && key == request && term == search { problem = error.localizedDescription }
    }
  }
}

struct MemoryPage: View {
  private struct Page: Codable, Equatable, Sendable {
    var title = ""
    var body = ""
    var revision: String?
    var links: [String: String]?
    var folder: String?
  }
  let connection: Connection
  let id: String
  var originContactID: String?
  @State private var mentioned: [PageSummary] = []
  @State private var mentionsError = false
  private var displayBody: String {
    (page.links ?? [:]).reduce(page.body) { body, pair in
      body.replacingOccurrences(of: "](memory:" + pair.key + ")", with: "](bok-item:" + pair.value + ")")
    }
  }

  private var linkedPages: [Item] {
    Set((page.links ?? [:]).values).map { target in
      var meta = Item.Meta()
      meta.linked = target
      return Item(id: target, kind: "memory", title: "", body: "", date: "", source: "Notebook", meta: meta)
    }
  }

  @State private var original: Page?
  @State private var page = Page()
  @State private var problem: String?
  @State private var saving = false
  @State private var editing = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Group {
      if editing {
        VStack(alignment: .leading, spacing: Measure.content) {
          if let problem { Text(problem).foregroundStyle(Ink.warning) }
          TextField("Title", text: $page.title, axis: .vertical)
            .font(TypeStyle.readingTitle)
            .lineLimit(1...2)
            .accessibilityLabel("Page title")
          TextEditor(text: $page.body)
            .font(TypeStyle.body).lineSpacing(4).scrollContentBackground(.hidden)
            .padding(.horizontal, -5)
            .accessibilityLabel("Markdown")
        }
        .padding(Measure.gutter).disabled(saving)
      } else if original != nil {
        ScrollView {
          VStack(alignment: .leading, spacing: Measure.gutter) {
            ReadingHeading(LibraryMarkdown.inline(page.title))
            if page.folder?.lowercased() == "people" {
              NotebookContact(name: page.title, pageID: id, origin: originContactID)
            }
            if !mentioned.isEmpty {
              VStack(alignment: .leading, spacing: Measure.gap) {
                Text(mentioned.contains(where: { $0.section == "Groups" }) ? "People and groups" : "People mentioned")
                  .font(TypeStyle.filter).foregroundStyle(Ink.secondary)
                  .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                  HStack(spacing: Measure.gap) {
                    ForEach(mentioned) { entry in
                      NavigationLink {
                        MemoryPage(connection: connection, id: entry.id)
                      } label: {
                        Label(entry.title, systemImage: entry.section == "Groups" ? "person.2" : "person.crop.circle")
                          .font(TypeStyle.detail).padding(.horizontal, Measure.inset)
                          .frame(minHeight: Measure.hit).background(Ink.surface, in: Capsule())
                      }.buttonStyle(ReadingPress())
                    }
                  }
                }.scrollIndicators(.hidden)
              }
            } else if mentionsError {
              Button("Retry related pages") { Task { await loadMentions() } }
            }
            ReplyText(text: displayBody, streaming: false, citations: [], loadPhotos: false,
                      originals: linkedPages) { UIPasteboard.general.string = $0 }
              .id(page.revision)
          }.frame(maxWidth: .infinity, alignment: .leading).padding(Measure.gutter)
        }
      } else if let problem {
        VStack(spacing: Measure.inset) {
          Text(problem).foregroundStyle(Ink.warning)
          Button("Try again") { Task { await load() } }.frame(minHeight: Measure.hit)
        }.padding(Measure.gutter)
      } else {
        LoadingRows("Opening page").padding(Measure.gutter)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .readingPage()
    .navigationTitle(editing ? "Edit memory" : "Notebook").navigationBarTitleDisplayMode(.inline)
    .scrollDismissesKeyboard(.interactively)
    .toolbar {
      if editing {
        Button("Cancel") {
          if let original { page = original }
          problem = nil
          editing = false
        }.disabled(saving)
        Button("Save") { Task { await save() } }
          .disabled(
            page == original || saving
              || page.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      } else if original != nil {
        Button("Edit") { editing = true }
      }
    }
    .task { if original == nil { await load() } }
    .task(id: original?.revision) { if original != nil { await loadMentions() } }
  }

  private func loadMentions() async {
    mentionsError = false
    do {
      let pages: [PageSummary] = try await connection.fetch("memory/pages")
      let candidates = pages.filter { ["People", "Groups"].contains($0.section) }
      let titles = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0.title) })
      let body = page.body
      let links = Set(linkedPages.map(\.id))
      let hits = await Task.detached(priority: .utility) {
        NotebookMentions.references(titles, in: body, explicit: links)
      }.value
      guard !Task.isCancelled else { return }
      mentioned = candidates.filter { $0.id != id && hits.contains($0.id) }
    } catch {
      if !Task.isCancelled { mentionsError = true }
    }
  }

  private func load() async {
    problem = nil
    do {
      page = try await connection.fetch("memory/pages/" + id)
      original = page
    } catch { if !Task.isCancelled { problem = error.localizedDescription } }
  }

  private func save() async {
    saving = true
    defer { saving = false }
    do {
      let _: Page = try await connection.fetch(
        "memory/pages/" + id, method: "PUT", json: JSONEncoder().encode(page))
      dismiss()
    } catch { problem = error.localizedDescription }
  }
}
