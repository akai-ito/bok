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
    PreviewRow(title: item.displayTitle, detail: LibraryMarkdown.preview(item.meta?.hook ?? item.source)) {
      DiscoveryArt(item: item)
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

struct DiscoveriesPage: View {
  @Environment(Session.self) var m
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        DiscoveryComposer()
        ForEach(m.findings) { item in
          NavigationLink {
            FindingPage(item: item)
          } label: {
            FindingPreview(item: item)
          }
          .buttonStyle(.plain)
        }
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
      }.padding(20)
    }.refreshable { await m.refresh() }
  }
}

struct FindingPage: View {
  @Environment(Session.self) var m
  @Environment(\.dismiss) var dismiss
  let item: Item
  @State private var saving = false
  @State private var saved = false
  @State private var note = ""
  private var kept: Bool { saved || item.meta?.state == "saved" }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 23) {
        item.readingTitle.font(.largeTitle.weight(.medium)).tracking(-0.8)
        if let hook = item.meta?.hook {
          Text(LibraryMarkdown.inline(hook)).tint(Ink.Data.water).font(.title3).foregroundStyle(Ink.accent).lineSpacing(3)
        }
        item.readingBody
        if let link = item.meta?.link, let url = URL(string: link), url.scheme == "https",
          AnswerMedia.webLink(url)
        {
          Link(destination: url) {
            Label(item.source, systemImage: "arrow.up.right").font(TypeStyle.cardTitle)
          }
        }
        if let why = item.meta?.why {
          DisclosureGroup("Why this?") {
            LibraryReading(why).font(.callout).foregroundStyle(Ink.secondary).padding(.vertical, 10)
          }
        }
        HStack {
          Button("Ask about this") { m.ask(about: item) }.buttonStyle(.glass)
          Spacer()
          Button(kept ? "Saved" : "Save", systemImage: kept ? "bookmark.fill" : "bookmark") {
            submit("saved")
          }.disabled(kept || saving).buttonStyle(.glass)
        }
        if !kept {
          Button("Dismiss discovery") { submit("dismissed") }.disabled(saving).foregroundStyle(
            Ink.secondary)
        }
        if !note.isEmpty { Text(note).font(TypeStyle.caption) }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
    }.sensoryFeedback(Feedback.confirm, trigger: saved)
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
