import ParallaxLogic
import SwiftUI

struct WebLink: Decodable, Sendable, Identifiable {
  let url, title: String
  var id: String { url }
  var destination: URL? {
    guard let link = URL(string: url), AnswerMedia.webLink(link) else { return nil }
    return link
  }
}
struct FormatDecision: Decodable, Sendable {
  let components: [String]
  let seconds: Double
}

private extension Event {
  var scope: String {
    let scope = detail?.components(separatedBy: " · ").first ?? "All sources"
    return scope.components(separatedBy: " + ").map { name in
      ["memory": "Notebook", "whatsapp": "WhatsApp", "chat": "Bok chats",
       "icloud": "iCloud", "gmail": "Gmail", "all": "All sources"][name]
        ?? name.prefix(1).uppercased() + name.dropFirst()
    }.joined(separator: " + ")
  }

  var milestone: String? {
    switch label {
    case "Web search":
      if action == "openPage" || action == "findInPage" {
        guard let page = links?.first else { return nil }
        return page.title.isEmpty ? page.destination?.host : page.title
      }
      let hosts = (links ?? []).compactMap { $0.destination?.host?.lowercased() }
      var seen = Set<String>()
      let names = hosts.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
        .filter { seen.insert($0).inserted }
      if !names.isEmpty { return "Found " + names.prefix(2).joined(separator: ", ") }
      return queries?.first
    case "Search sources":
      let count = outcome?.components(separatedBy: " · ").first
      return [scope, count].compactMap { $0 }.joined(separator: " · ")
    case "Open item": return matches?.first?.displayTitle
    case "Shell", "Command":
      guard let detail, detail.contains(" · ") else { return nil }
      return detail
    default: return nil
    }
  }

  var activityTitle: String {
    if action == "openPage" { return "Opened page" }
    if action == "findInPage" { return "Find on page" }
    switch label {
    case "Shell", "Command": return "Command"
    case "Open item":
      if let match = matches?.first {
        let source = match.kind == "chat" ? "Bok chat" : match.source
        return detail == "Thread" ? "Thread · " + source : "Opened · " + source
      }
      return "Open item"
    case "Search sources": return "Search"
    default: return label ?? "Activity"
    }
  }

  var activityIcon: String {
    switch label {
    case "Progress": "text.bubble"
    case "Web search": "globe"
    case "Shell", "Command": "terminal"
    case "Open item":
      switch matches?.first?.kind {
      case "memory": "book.closed"
      case "mail": "envelope"
      case "event": "calendar"
      case "message", "chat": "bubble.left"
      case "contact": "person"
      default: "doc.text"
      }
    case "Write page", "Notebook": "book.closed"
    case "Change mail", "Save draft": "envelope"
    case "Calendar event": "calendar"
    case "Contact card": "person"
    case "Search sources": "magnifyingglass"
    default: "wrench.and.screwdriver"
    }
  }

  var activitySubject: String? {
    if let command { return command }
    if let query = queries?.first { return query }
    if let host = links?.first?.destination?.host {
      return [host, pattern].compactMap { $0 }.joined(separator: " · ")
    }
    if label == "Open item", let match = matches?.first {
      return match.displayTitle
    }
    return detail
  }
}

struct ToolProgress: View {
  let events: [Event]
  let waiting, streaming: Bool
  let citations: [WebLink]
  @State private var showing = false
  @State private var cards = PlaceCards()

  private func liveLabel(_ event: Event?) -> String {
    guard let event else { return "Working" }
    if event.label == "Web search" {
      if let host = event.links?.first?.destination?.host { return "Checking " + host }
      return "Searching the web"
    }
    if event.label == "Search sources" { return "Searching " + event.scope }
    if event.label == "Open item" { return "Reading the original" }
    return event.detail ?? event.activityTitle
  }

  // Only show actual results. Search hits are not proof that a page was read.
  private func trail(_ steps: [Event]) -> [Event] {
    var seen = Set<String>()
    return steps.reversed().filter { event in
      guard event.state == "finished", event.failed != true, let title = event.milestone else {
        return false
      }
      return seen.insert(title).inserted
    }.prefix(2).reversed()
  }

  var body: some View {
    let steps = events.filter { $0.label != "Working" && ($0.label != "Progress" || !streaming) }
    let active = steps.last { $0.state == "started" }
    let working = streaming && (waiting || active != nil)
    let web = steps.contains { $0.label == "Web search" }
    if steps.isEmpty && citations.isEmpty {
      if working { WorkingLabel(title: "Working") }
    } else {
      Button {
        showing = true
      } label: {
        VStack(alignment: .leading, spacing: Measure.gap) {
          if working && waiting {
            ForEach(trail(steps), id: \.ref) { event in
              HStack(spacing: Measure.gap) {
                Image(systemName: event.activityIcon).glyph(14)
                  .frame(width: 18).foregroundStyle(event.label == "Web search" ? Ink.Data.web : Ink.Data.water)
                Text(verbatim: event.milestone ?? "").lineLimit(1).truncationMode(.tail)
              }.font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            }
          }
          HStack(spacing: Measure.gap) {
            if working {
              Image(systemName: active?.activityIcon ?? "sparkles").glyph(14).frame(width: 18)
              WorkingLabel(title: liveLabel(active)).lineLimit(1)
              if steps.count > 1 {
                Text("\(steps.count) steps").font(TypeStyle.caption).monospacedDigit().fixedSize()
              }
            } else {
              Image(systemName: web ? "globe" : "text.magnifyingglass").glyph(14)
              Text(steps.isEmpty ? "Sources" : "Activity")
              if !citations.isEmpty { Text("· \(citations.count) cited") }
            }
            Image(systemName: "chevron.down").glyph(11)
          }.font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
        .frame(minHeight: Measure.hit, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("Show activity")
      .sheet(isPresented: $showing) {
        NavigationStack {
          ScrollView {
            VStack(alignment: .leading, spacing: Measure.inset) {
              VStack(alignment: .leading, spacing: Measure.tight) {
                ForEach(steps.indices, id: \.self) { i in
                  let event = steps[i]
                  if event.label == "Progress", let note = event.detail {
                    SelectablePassage(LibraryMarkdown.inline(note), style: .subheadline, spacing: 3)
                      .padding(.vertical, Measure.inset)
                  } else {
                    ActivityStep(event: event, streaming: streaming, showing: $showing)
                  }
                }
              }
              if !citations.isEmpty {
                Text("Cited in the answer").font(TypeStyle.headline).accessibilityAddTraits(.isHeader)
                ForEach(Array(citations.enumerated()), id: \.element.id) { index, link in
                  ActivityLink(link: link, number: index + 1)
                }
              }
            }.padding(Measure.gutter).frame(maxWidth: .infinity, alignment: .leading)
          }.background(Ink.canvas)
            .navigationTitle("Activity").navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .confirmationAction) { Button("Done") { showing = false } }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
          cards.open(url) ? .handled : .systemAction
        })
        .modifier(PlaceCardPresenter(cards: cards))
        .presentationDetents([.large])
      }
    }
  }
}

private struct ActivityStep: View {
  let event: Event
  let streaming: Bool
  @Binding var showing: Bool
  @State private var expanded = false
  private var links: [WebLink] { event.links ?? [] }
  private var matches: [Item] { event.matches ?? [] }
  private var live: Bool { event.state == "started" && streaming }
  private var failure: Bool { event.failed == true }
  private var canExpand: Bool {
    event.elapsed != nil || !matches.isEmpty || !links.isEmpty || event.command != nil || (event.queries?.count ?? 0) > 1
      || (event.activitySubject?.count ?? 0) > 72
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      if canExpand {
        Button { expanded.toggle() } label: { heading }
          .buttonStyle(.plain)
          .accessibilityIdentifier("Activity step")
          .accessibilityValue(expanded ? "Expanded" : "Collapsed")
      } else {
        heading
      }
      if expanded {
        VStack(alignment: .leading, spacing: Measure.tight) {
          if let command = event.command {
            SelectablePassage(AttributedString(command), style: .footnote, monospaced: true)
              .fixedSize(horizontal: false, vertical: true)
              .padding(Measure.inset).frame(maxWidth: .infinity, alignment: .leading)
              .background(Ink.underlay, in: .rect(cornerRadius: Measure.inset))
          }
          ForEach((event.queries ?? []).dropFirst(), id: \.self) { q in
            SelectablePassage(AttributedString(q), style: .subheadline)
          }
          ForEach(links) { link in ActivityLink(link: link) }
          ForEach(matches) { match in
            NavigationLink {
              ActivitySource(match: match, showing: $showing)
            } label: {
              LibraryRow(item: match)
            }.buttonStyle(.plain).accessibilityIdentifier("Activity result")
          }
        }.padding(.leading, 30 + Measure.inset)
      }
    }
  }

  private var tint: Color {
    if failure { return Ink.warning }
    switch event.activityIcon {
    case "terminal": return Ink.Data.studio
    case "globe": return Ink.Data.web
    case "book.closed", "calendar": return Ink.Data.plans
    case "bubble.left", "envelope", "person": return Ink.Figure.rose
    default: return Ink.Data.water
    }
  }

  private var subject: String {
    if event.command != nil && expanded { return event.activityTitle }
    let topic = event.activitySubject ?? ""
    if event.label == "Search sources", let pair = topic.range(of: " · ") {
      return String(topic[pair.upperBound...])
    }
    return topic.isEmpty ? event.activityTitle : topic
  }

  private var context: String? {
    if failure { return event.outcome ?? "Failed" }
    if event.state == "started" && !streaming { return "No result recorded" }
    if event.label == "Search sources" { return event.milestone }
    if event.label == "Open item", let match = matches.first {
      let source = match.kind == "chat" ? "Bok chat" : match.source
      return event.detail == "Thread" ? source + " · " + (event.outcome ?? "Thread") : source
    }
    if !links.isEmpty { return links.count == 1 ? "1 page" : "\(links.count) pages" }
    return event.outcome == subject ? nil : event.outcome
  }

  private var heading: some View {
    HStack(alignment: .top, spacing: Measure.inset) {
      Image(systemName: event.activityIcon).glyph(15)
        .foregroundStyle(tint).frame(width: 30, height: 30)
        .background(tint.opacity(0.10), in: Circle())
        .accessibilityLabel(event.activityTitle)
      VStack(alignment: .leading, spacing: Measure.tight) {
        Text(verbatim: subject)
          .font(event.command == nil ? TypeStyle.detail : .system(.footnote, design: .monospaced))
          .foregroundStyle(Ink.passage).lineLimit(expanded ? nil : 2)
          .fixedSize(horizontal: false, vertical: true)
        if let context, !expanded || failure || event.outcome == nil {
          HStack(alignment: .firstTextBaseline, spacing: Measure.tight) {
            if failure { Image(systemName: "exclamationmark.circle") }
            Text(verbatim: context)
          }.font(TypeStyle.caption).foregroundStyle(failure ? Ink.warning : Ink.secondary)
        }
        if expanded {
          HStack {
            if subject != event.activityTitle {
              if event.label == "Search sources", let scope = event.detail?.components(separatedBy: " · ").first {
                Text(verbatim: scope)
              } else { Text(verbatim: event.activityTitle) }
            }
            if let seconds = event.elapsed {
              Text("\(seconds, specifier: "%.1f") s").monospacedDigit()
            }
          }.font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          if let outcome = event.outcome, !failure && outcome != subject {
            Text(verbatim: outcome).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      if live {
        LoadingMark().controlSize(.small).accessibilityLabel("In progress")
      } else if canExpand {
        Image(systemName: expanded ? "chevron.up" : "chevron.down")
          .glyph(11).foregroundStyle(Ink.secondary).frame(height: Measure.glyph)
      }
    }
    .multilineTextAlignment(.leading).frame(minHeight: Measure.hit)
    .padding(.vertical, Measure.tight).contentShape(Rectangle())
  }
}

struct ActivitySource: View {
  let match: Item
  @Binding var showing: Bool
  @Environment(Session.self) private var session
  @State private var loaded: Item?
  @State private var issue: String?

  var body: some View {
    Group {
      if let connection = session.connection {
        if match.kind == "memory", let id = match.meta?.linked {
          MemoryPage(connection: connection, id: id)
        } else if let loaded {
          switch loaded.kind {
          case "message": MessageMatch(item: loaded)
          case "discovery": FindingPage(item: loaded)
          default: ItemPage(item: loaded)
          }
        } else if let issue {
          ContentUnavailableView("Couldn’t open item", systemImage: "doc.text",
            description: Text(verbatim: issue))
        } else {
          WorkingLabel(title: "Opening original").task(id: match.id) {
            do {
              let item: Item = try await connection.fetch("records/" + match.id)
              guard !Task.isCancelled, session.connection == connection else { return }
              if item.kind == "chat" {
                showing = false
                await session.open(item)
              } else {
                loaded = item
              }
            } catch {
              if !Task.isCancelled { issue = error.localizedDescription }
            }
          }
        }
      } else {
        ContentUnavailableView("Connect to open this item", systemImage: "wifi.slash")
      }
    }
  }
}

private struct ActivityLink: View {
  let link: WebLink
  var number: Int? = nil
  var body: some View {
    if let url = link.destination {
      Link(destination: url) {
        HStack(spacing: Measure.inset) {
          if let number {
            Text("[\(number)]").font(TypeStyle.detail.bold()).monospacedDigit()
              .foregroundStyle(Ink.Data.water).fixedSize()
          }
          VStack(alignment: .leading, spacing: Measure.tight) {
            Text(verbatim: LibraryMarkdown.preview(link.title)).font(TypeStyle.cardTitle).lineLimit(3)
            if let host = url.host, host != link.title {
              Text(verbatim: host).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
            }
          }
          Spacer()
          Image(systemName: "arrow.up.right").glyph(14)
        }.frame(minHeight: Measure.hit).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityIdentifier("Source link")
    }
  }
}
