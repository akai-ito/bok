import ParallaxLogic
import SwiftUI

struct Shelf: Decodable, Sendable {
  let featured: String?
  let items: [Item]
}

extension Session {
  func research(_ topic: String) {
    guard !researching, let connection else { return }
    let originalAccount = account
    researching = true
    researchNote = ""
    Task {
      defer { if account == originalAccount { researching = false } }
      do {
        struct Result: Decodable, Sendable { let found: Bool }
        let data = try JSONEncoder().encode(["topic": topic])
        let result: Result = try await connection.fetch("discoveries", method: "POST", json: data)
        guard account == originalAccount else { return }
        if !result.found { researchNote = "Nothing new was strong enough to keep." }
        await refresh()
      } catch { if account == originalAccount { researchNote = error.localizedDescription } }
    }
  }
}

struct DiscoveryArt: View {
  let item: Item
  var body: some View {
    if item.meta?.link?.localizedCaseInsensitiveContains("pulfrich") == true {
      Canvas { context, size in
        let centre = CGPoint(x: size.width / 2, y: -7)
        let radius = size.height * 0.83
        let scale = size.height / Measure.artSize
        let bobRadius = 6 * sqrt(scale)
        let focus = CGPoint(x: centre.x + 11 * scale, y: centre.y + radius - 1.5 * scale)
        context.fill(
          Path(CGRect(origin: .zero, size: size)),
          with: .radialGradient(
            Gradient(colors: [Ink.Figure.moon, Ink.Figure.shadow, Ink.Figure.night]),
            center: focus, startRadius: 0, endRadius: size.height * 0.94))
        var swing = Path()
        swing.addArc(
          center: centre, radius: radius, startAngle: .degrees(52), endAngle: .degrees(128),
          clockwise: false)
        context.stroke(swing, with: .color(.white.opacity(0.41)), lineWidth: 0.7)
        for dx in stride(from: -17, through: 11, by: 7) {
          let offset = CGFloat(dx) * scale
          let x = centre.x + offset
          let y = centre.y + sqrt(radius * radius - offset * offset)
          var wire = Path()
          wire.move(to: centre)
          wire.addLine(to: CGPoint(x: x, y: y))
          let alpha = dx == 11 ? 0.88 : 0.14
          context.stroke(wire, with: .color(.white.opacity(alpha)), lineWidth: 0.85)
          let bob = Path(
            ellipseIn: CGRect(
              x: x - bobRadius, y: y - bobRadius, width: bobRadius * 2, height: bobRadius * 2))
          let gradient = Gradient(colors: [Color.white, Ink.Figure.highlight, Ink.Figure.falloff])
          context.opacity = alpha
          context.fill(
            bob,
            with: .radialGradient(
              gradient, center: CGPoint(x: x - bobRadius / 3, y: y - bobRadius / 2),
              startRadius: 0, endRadius: bobRadius * 1.65))
          context.opacity = 1
        }
      }
    } else {
      Text("📖").font(.system(size: 34)).saturation(0.45)
    }
  }
}

struct FindingPreview: View {
  let item: Item
  var body: some View {
    let summary = LibraryMarkdown.preview(item.meta?.hook ?? item.source)
    if let details = item.meta?.discovery {
      HStack(alignment: .firstTextBaseline, spacing: Measure.inset) {
        VStack(alignment: .leading, spacing: Measure.tight) {
          HStack(spacing: Measure.gap) {
            Text(verbatim: item.source)
            if !details.photos.isEmpty { Image(systemName: "photo") }
          }.font(TypeStyle.caption).foregroundStyle(Ink.Data.water)
          Text(verbatim: item.displayTitle).font(.system(.title3, design: .serif))
          Text(verbatim: summary).font(TypeStyle.detail).foregroundStyle(Ink.passage).lineLimit(2)
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Ink.secondary)
      }
      .multilineTextAlignment(.leading).contentShape(Rectangle())
    } else {
      PreviewRow(title: item.displayTitle, detail: summary) {
        DiscoveryArt(item: item)
      }
    }
  }
}

struct DiscoveryComposer: View {
  @Environment(Session.self) var m
  @State private var topic = ""
  @State private var composing = false
  @FocusState private var writing: Bool
  private var trimmed: String { topic.trimmingCharacters(in: .whitespacesAndNewlines) }
  var body: some View {
    VStack(alignment: .leading, spacing: Measure.inset) {
      if m.researching {
        WorkingLabel(title: "Checking sources. You can leave this page.")
      } else if m.connection != nil {
        if composing {
          TextField("A public topic to explore", text: $topic, axis: .vertical)
            .lineLimit(2...5).focused($writing).padding(16).tile()
          HStack {
            Button("Cancel") { composing = false }
            Spacer()
            Button("Research") {
              m.research(trimmed)
              composing = false
              topic = ""
            }.buttonStyle(.glass).disabled(!(5...300).contains(trimmed.unicodeScalars.count))
          }
        } else {
          Button("Explore a topic", systemImage: "plus") {
            composing = true
            writing = true
          }.buttonStyle(.glass)
        }
      } else {
        Text("Connect a server in Settings to research a topic.").font(TypeStyle.detail)
          .foregroundStyle(Ink.secondary)
      }
      if !m.researchNote.isEmpty {
        Text(m.researchNote).font(TypeStyle.detail).foregroundStyle(.secondary)
      }
    }
  }
}

private struct DiscoveryPhotos: View {
  let item: Item

  var body: some View {
    if let details = item.meta?.discovery {
      if !details.photos.isEmpty {
        ReplyGallery(items: details.photos, citations: [:], loadPhotos: true, credit: details.credits)
      } else if let topic = item.meta?.topic, let link = item.meta?.link,
        let url = URL(string: link), let request = VenuePreview(topic: topic, publisher: url)
      {
        VenuePhoto(request: request, thumbnail: false).id(request)
      }
    }
  }
}

/// Read in place, then open an entry without losing the scroll position.
struct DiscoveryFeed: View {
  @Environment(Session.self) private var m
  @State private var selection = ""

  private var choices: [(String, String)] {
    let categories = Set(m.findings.compactMap { $0.meta?.category })
    let labels = [("book", "Books"), ("company", "Companies"), ("restaurant", "Restaurants"),
                  ("travel", "Travel"), ("activity", "Activities"), ("essay", "Essays"),
                  ("event", "Events"), ("festival", "Festivals"), ("film", "Films"),
                  ("service", "Services"), ("technology", "Technology"),
                  ("venue", "Venues"), ("workshop", "Workshops")]
    return [("", "All")] + labels.filter { categories.contains($0.0) }
  }

  var body: some View {
    LazyVStack(alignment: .leading, spacing: Measure.gutter) {
      if m.findings.isEmpty {
        ContentUnavailableView(
          "No discoveries yet", systemImage: "sparkle.magnifyingglass",
          description: Text("Explore a topic above. Research from messages and mail will appear here too."))
      }
      let filters = choices
      let showAll = selection.isEmpty || !filters.contains { $0.0 == selection }
      if filters.count > 2 || !showAll {
        ScopeStrip(values: filters, selection: $selection)
      }
      ForEach(m.findings.filter { showAll || $0.meta?.category == selection }) { item in
        VStack(alignment: .leading, spacing: Measure.inset) {
          DiscoveryPhotos(item: item)
          NavigationLink {
            FindingPage(item: item)
              .navigationTitle("Discovery").navigationBarTitleDisplayMode(.inline)
          } label: {
            VStack(alignment: .leading, spacing: Measure.gap) {
              HStack(spacing: Measure.gap) {
                Text(verbatim: item.source).foregroundStyle(Ink.Data.water)
                Spacer(minLength: 0)
                if item.meta?.state == "saved" {
                  Image(systemName: "bookmark.fill").accessibilityLabel("Saved")
                }
                if let date = LibraryGroup.date(item.date) {
                  Text(date, format: .dateTime.day().month(.abbreviated))
                }
              }.font(TypeStyle.caption).foregroundStyle(Ink.secondary)
              Text(verbatim: item.displayTitle)
                .font(.system(.title2, design: .serif).weight(.medium))
                .foregroundStyle(Ink.primary)
              if let hook = item.meta?.hook, !hook.isEmpty {
                Text(verbatim: LibraryMarkdown.preview(hook)).font(TypeStyle.detail)
                  .foregroundStyle(Ink.passage).lineSpacing(3)
              }
              Text(verbatim: LibraryMarkdown.preview(item.body))
                .font(TypeStyle.body).lineSpacing(4).lineLimit(5).foregroundStyle(Ink.passage)
              HStack(spacing: Measure.tight) {
                Text("Read more")
                Image(systemName: "chevron.right").glyph(11)
              }.font(TypeStyle.filter).foregroundStyle(Ink.Data.water).padding(.top, Measure.tight)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Measure.content)
            .multilineTextAlignment(.leading).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("Open discovery")
        }
        .background(Ink.underlay, in: .rect(cornerRadius: Measure.cardRadius))
      }
    }
  }
}

struct DiscoveriesPage: View {
  @Environment(Session.self) var m
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Measure.content) {
        DiscoveryComposer()
        if m.connection == nil {
          Text("Interactive example").font(TypeStyle.detail).foregroundStyle(Ink.secondary).padding(
            .top, 10)
          NavigationLink {
            ScrollView { AnswerSurface().padding(22) }
          } label: {
            HStack(spacing: 14) {
              Image(systemName: "tram.fill").glyph(21).foregroundStyle(Ink.accent).frame(
                width: 45, height: 45
              )
              .background(Ink.raised, in: .rect(cornerRadius: 12))
              Text("The last train home").font(TypeStyle.label)
              Spacer()
              Image(systemName: "chevron.right").glyph(13).foregroundStyle(.secondary)
            }.padding(12).tile()
          }.accessibilityLabel("The last train home")
        } else {
          DiscoveryFeed()
        }
      }.padding(20)
    }.refreshable { await m.refresh() }
  }
}

struct FindingPage: View {
  @Environment(Session.self) var m
  @Environment(\.dismiss) var dismiss
  let item: Item
  var changed: ((String) -> Void)? = nil
  @State private var saving = false
  @State private var saved = false
  @State private var note = ""
  private var kept: Bool { saved || item.meta?.state == "saved" }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Measure.gutter) {
        VStack(alignment: .leading, spacing: Measure.gap) {
          HStack(alignment: .firstTextBaseline, spacing: Measure.gap) {
            Label("Discovery", systemImage: "sparkle.magnifyingglass")
              .foregroundStyle(Ink.Data.water)
            if let date = LibraryGroup.date(item.date) {
              Text(date, format: .dateTime.day().month(.abbreviated).year())
                .foregroundStyle(Ink.secondary)
            }
          }.font(TypeStyle.caption)
          item.readingTitle.font(.system(.largeTitle, design: .serif).weight(.medium))
            .tracking(-0.5).accessibilityAddTraits(.isHeader)
          if let hook = item.meta?.hook, !hook.isEmpty, hook != item.body {
            Text(LibraryMarkdown.inline(hook)).tint(Ink.Data.water)
              .font(.body).foregroundStyle(Ink.passage).lineSpacing(3)
          }
        }
        DiscoveryReading(item: item)
        if !kept {
          Button("Dismiss discovery") { submit("dismissed") }.disabled(saving)
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary).frame(minHeight: Measure.hit)
        }
        if !note.isEmpty { Text(note).font(TypeStyle.caption) }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(Measure.gutter)
    }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button(kept ? "Saved" : "Save", systemImage: kept ? "bookmark.fill" : "bookmark") {
          submit("saved")
        }.disabled(kept || saving)
      }
    }
    .sensoryFeedback(Feedback.confirm, trigger: saved)
  }

  func submit(_ action: String) {
    guard let c = m.connection else {
      note = "Server disconnected."
      return
    }
    saving = true
    Task {
      defer { saving = false }
      do {
        let _: [String: String] = try await c.fetch(
          "discoveries/" + item.id + "/" + action, method: "POST", json: Data("{}".utf8))
        guard c.token == m.connection?.token else { return }
        if action == "dismissed" { ItemReminder.remove(discovery: item.id) }
        changed?(action)
        if action == "saved" {
          saved = true
          note = "Find this again in Library → Saved."
        } else {
          dismiss()
        }
        await m.refresh()
      } catch { note = error.localizedDescription }
    }
  }
}

/// Resolve the exact record only when the reader asks for context.
private struct DiscoveryOrigin: View {
  @Environment(Session.self) private var session
  let id: String
  @State private var original: Item?
  @State private var unavailable = false

  var body: some View {
    if let original {
      NavigationLink {
        if original.kind == "message" { MessageMatch(item: original) }
        else { ItemPage(item: original) }
      } label: {
        HStack(spacing: Measure.gap) {
          LibraryRow(item: original)
          Image(systemName: "chevron.right").font(.caption).foregroundStyle(Ink.Data.water)
        }
        .padding(.horizontal, Measure.inset)
        .background(Ink.underlay, in: .rect(cornerRadius: Measure.inset))
      }.buttonStyle(.plain)
        .accessibilityIdentifier("Discovery original")
        .accessibilityHint("Opens the original in context")
    } else if unavailable {
      Text("Original unavailable").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
    } else {
      WorkingLabel(title: "Finding original").task(id: id) {
        guard let connection = session.connection, !id.isEmpty,
          id.allSatisfy({ $0.isHexDigit || $0 == "-" })
        else { unavailable = true; return }
        let row: Item? = try? await connection.fetch("records/" + id)
        guard !Task.isCancelled, connection == session.connection else { return }
        guard let row, row.id == id, ["message", "mail"].contains(row.kind)
        else { unavailable = true; return }
        original = row
      }
    }
  }
}

/// Library bookmarks keep the same photos, references and editable follow-ups.
struct DiscoveryReading: View {
  @Environment(Session.self) private var m
  let item: Item
  @State private var showingContext = false
  private var research: DiscoveryDetails? { item.meta?.discovery }

  private var references: [WebLink] {
    var sources = (research?.references ?? []).map { WebLink(url: $0.url, title: $0.title) }
    if let primary = item.meta?.link {
      sources.insert(WebLink(url: primary, title: item.meta?.publisher ?? item.source), at: 0)
    }
    var seen = Set<URL>()
    return sources.filter {
      guard let url = $0.destination else { return false }
      return seen.insert(url).inserted
    }
  }

  var body: some View {
    if let why = item.meta?.why, !why.isEmpty {
      DisclosureGroup("Why this?", isExpanded: $showingContext) {
        VStack(alignment: .leading, spacing: Measure.gap) {
          LibraryReading(why)
          if showingContext, let origins = research?.origins, !origins.isEmpty {
            ForEach(origins, id: \.self) { id in
              DiscoveryOrigin(id: id)
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, Measure.inset)
      }.font(TypeStyle.filter).tint(Ink.Data.water)
    }
    DiscoveryPhotos(item: item)
    item.readingBody
    if let id = item.kind == "saved" ? item.meta?.origin : item.id {
      ItemReminder(discovery: id).tint(Ink.Data.water)
    }
    if !references.isEmpty {
      VStack(alignment: .leading, spacing: Measure.gap) {
        heading("Sources")
        ForEach(references) { source in
          if let url = source.destination {
            Link(destination: url) {
              HStack(spacing: Measure.inset) {
                VStack(alignment: .leading, spacing: Measure.tight) {
                  Text(verbatim: LibraryMarkdown.preview(source.title))
                    .font(TypeStyle.cardTitle).foregroundStyle(Ink.primary)
                  if let host = url.host, host != source.title {
                    Text(verbatim: host).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
                  }
                }
                Spacer(minLength: Measure.tight)
                Image(systemName: "arrow.up.right").font(.footnote)
                  .foregroundStyle(Ink.Data.water)
              }.frame(minHeight: Measure.hit).contentShape(Rectangle())
            }.buttonStyle(.plain).multilineTextAlignment(.leading)
          }
        }
      }
    }
    VStack(alignment: .leading, spacing: Measure.gap) {
      if let prompts = research?.prompts, !prompts.isEmpty {
        heading("Continue in Bok")
        ForEach(prompts, id: \.self) { prompt in
          Button { ask(prompt) } label: {
            HStack(spacing: Measure.inset) {
              Text(verbatim: prompt).font(TypeStyle.cardTitle).multilineTextAlignment(.leading)
              Spacer(minLength: Measure.tight)
              Image(systemName: "arrow.up.left").font(.footnote)
            }
            .padding(.horizontal, Measure.content).padding(.vertical, Measure.inset)
            .frame(minHeight: Measure.hit).contentShape(Rectangle()).tile()
          }.buttonStyle(.plain).accessibilityHint("Opens an editable question with the discovery attached")
        }
      }
      Button("Ask about this", systemImage: "bubble.left") { ask() }
        .font(TypeStyle.filter).frame(minHeight: Measure.hit).tint(Ink.Data.water)
    }
  }

  private func heading(_ label: String) -> some View {
    Text(label).font(TypeStyle.headline).accessibilityAddTraits(.isHeader)
  }

  private func ask(_ prompt: String = "") {
    m.ask(about: item)
    if !prompt.isEmpty {
      m.input = m.input.isEmpty ? prompt : m.input + "\n\n" + prompt
    }
  }
}
