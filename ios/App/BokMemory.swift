import SwiftUI

private struct PageSummary: Identifiable, Decodable, Sendable {
  let id, title, preview: String
  let selected, imported: Bool?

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
        NavigationLink("Choose pages to import") {
          MemoryImport(connection: connection, pages: archive)
        }
      } else if archive == nil {
        ProgressView("Checking for pages")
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

  init(connection: Connection, pages: [PageSummary]) {
    self.connection = connection
    self.pages = pages
    _chosen = State(
      initialValue: Set(pages.filter { $0.selected == true && $0.imported != true }.map(\.id)))
  }

  var body: some View {
    List {
      if let problem { Text(problem).foregroundStyle(Ink.warning) }
      if busy {
        ProgressView()
      } else {
        Section {
          Button("Select all available pages") {
            chosen = Set(pages.filter { $0.imported != true }.map(\.id))
          }
          Button("Clear selection") { chosen.removeAll() }
        } footer: {
          Text(
            "These pages come from the private archive on your Bok server. Import copies the selected pages immediately. Existing notebook pages stay as they are."
          )
        }
        ForEach(pages.filter { $0.matches(query) }) { page in
          VStack(alignment: .leading, spacing: Measure.gap) {
            if page.imported == true {
              Label(page.title, systemImage: "checkmark.circle.fill")
                .foregroundStyle(Ink.secondary)
              Text("Already imported").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            } else {
              Toggle(
                isOn: Binding(
                  get: { chosen.contains(page.id) },
                  set: { selected in
                    if selected { chosen.insert(page.id) } else { chosen.remove(page.id) }
                  })
              ) { Text(page.title).font(TypeStyle.label) }.tint(Ink.success)
            }
            if !page.preview.isEmpty {
              DisclosureGroup("Preview") {
                Text(page.preview).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
                  .textSelection(.enabled)
              }
            }
          }
        }
      }
    }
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
        .background(Ink.canvas)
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
  var body: some View {
    List {
      if let problem {
        Text(problem).foregroundStyle(Ink.warning)
        Button("Try again") { Task { await load() } }
      } else if busy {
        ProgressView()
      } else if pages.isEmpty {
        ContentUnavailableView("No memory pages yet", systemImage: "book.closed")
      } else {
        ForEach(pages.filter { $0.matches(query) }) { page in
          NavigationLink {
            PageEditor(connection: connection, id: page.id)
          } label: {
            VStack(alignment: .leading, spacing: Measure.tight) {
              Text(page.title).font(TypeStyle.label)
              Text(page.preview).lineLimit(2).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            }
          }
        }
      }
    }
    .navigationTitle("Memory pages")
    .searchable(text: $query, prompt: "Titles and previews")
    .refreshable { await load() }
    .task { await load() }
  }
  private func load() async {
    problem = nil
    defer { busy = false }
    do { pages = try await connection.fetch("memory/pages") } catch {
      if !Task.isCancelled { problem = error.localizedDescription }
    }
  }
}

private struct PageEditor: View {
  private struct Page: Codable, Equatable, Sendable {
    var title = ""
    var body = ""
    var revision: String?
  }
  let connection: Connection
  let id: String
  @State private var original: Page?
  @State private var page = Page()
  @State private var problem: String?
  @State private var saving = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Form {
      if let problem { Text(problem).foregroundStyle(Ink.warning) }
      if original != nil {
        Section("Title") {
          TextField("Title", text: $page.title, axis: .vertical).accessibilityLabel("Page title")
        }
        Section("Markdown") {
          TextEditor(text: $page.body).frame(minHeight: 360)
        }
      } else if problem == nil {
        ProgressView()
      }
    }
    .navigationTitle("Edit memory").navigationBarTitleDisplayMode(.inline)
    .scrollDismissesKeyboard(.interactively)
    .toolbar {
      Button("Save") { Task { await save() } }
        .disabled(
          original == nil || page == original || saving
            || page.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .task {
      do {
        page = try await connection.fetch("memory/pages/" + id)
        original = page
      } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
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
