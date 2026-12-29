import SwiftUI
import ParallaxLogic

enum LibrarySection: String, Hashable {
  case discoveries = "Discoveries"
  case mail = "Mail"
  case messages = "Messages"
  case notebook = "Notebook"
  case saved = "Saved"
  case drafts = "Drafts"
  case practice = "Mot juste"

  @MainActor @ViewBuilder func page(for session: Session) -> some View {
    switch self {
    case .discoveries: DiscoveriesPage()
    case .messages: MessageConversations()
    case .mail: MailActivity()
    case .notebook:
      if let connection = session.connection { MemoryPages(connection: connection) }
      else { ContentUnavailableView("Connect to open Notebook", systemImage: "wifi.slash") }
    case .saved: IndexPage(page: .saved)
    case .practice: MotJuste()
    case .drafts: IndexPage(page: .draft)
    }
  }
}

struct LibraryPage: View {
  @Environment(Session.self) private var m
  @Environment(\.dynamicTypeSize) private var size
  @State private var answerLab = false
  @State private var unreadChats = 0
  @State private var bookmarks: [Item]?
  @State private var request = UUID()
  @Binding var section: LibrarySection?
  #if DEBUG
    @State private var lab = false
  #endif

  private var visible: Bool { m.area == .library && m.sheet == nil && section == nil }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Measure.gutter) {
        discoveries
        shortcuts
        if m.connection != nil {
          work
          if !m.drafts.isEmpty { drafts }
        }
        saved
        Button { section = .practice } label: {
          HStack(spacing: Measure.inset) {
            Image(systemName: "text.quote").font(.title3).foregroundStyle(Ink.Data.water)
            VStack(alignment: .leading, spacing: Measure.tight) {
              Text("Mot juste").font(.system(.title3, design: .serif))
              Text("A minute with words").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            }
            Spacer()
            arrow
          }.padding(Measure.content).frame(maxWidth: .infinity, alignment: .leading)
            .background(Ink.Data.water.opacity(0.10), in: .rect(cornerRadius: Measure.cardRadius))
            .contentShape(Rectangle())
        }.accessibilityLabel("Mot juste")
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
  }

  private var work: some View {
    let latest = m.latestUpdate
    let unread = (latest?.date ?? "") > m.lastSeenUpdate
    return Button {
      Task { await m.openUpdates() }
    } label: {
      VStack(alignment: .leading, spacing: Measure.inset) {
        HStack {
          if unread { Circle().fill(Ink.Data.water).frame(width: 7, height: 7).accessibilityLabel("Unread") }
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
        section = .drafts
      } label: {
        HStack(spacing: Measure.gap) {
          Image(systemName: "square.and.pencil")
          Text("Drafts for review").font(TypeStyle.headline)
          Text(m.drafts.count.formatted()).font(TypeStyle.filter)
          Spacer()
          arrow
        }.foregroundStyle(Ink.review).frame(minHeight: Measure.hit).contentShape(Rectangle())
      }.accessibilityLabel("Drafts for review").accessibilityValue(m.drafts.count.formatted())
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

  private var discoveries: some View {
    let fresh = m.findings.filter { ($0.meta?.reading ?? "unread") == "unread" }
    let topics = fresh.prefix(2).map { $0.meta?.topic ?? $0.displayTitle }
    let cover = fresh.first?.meta?.discovery?.photos.first?.url
    return Button {
      m.libraryItem = nil
      section = .discoveries
    } label: {
      DiscoveryCover(count: fresh.count, topics: topics, image: cover)
    }
    .accessibilityLabel("Discoveries")
    .accessibilityValue(topics.joined(separator: ", "))
    .accessibilityHint("Browse research and explore new topics")
  }

  private var saved: some View {
    Button {
      m.libraryItem = nil
      section = .saved
    } label: {
      HStack(spacing: Measure.inset) {
        Image(systemName: "bookmark.fill").font(.title3).foregroundStyle(Ink.Data.strength)
        VStack(alignment: .leading, spacing: Measure.tight) {
          Text("Saved").font(TypeStyle.cardTitle)
          if let item = bookmarks?.first {
            Text(verbatim: item.meta?.restricted == true ? "Private bookmark" : item.displayTitle)
              .font(TypeStyle.detail).foregroundStyle(Ink.secondary).lineLimit(1)
          }
        }
        Spacer(minLength: 0)
        arrow
      }
      .padding(.horizontal, Measure.content).padding(.vertical, Measure.inset)
      .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
      .background(Ink.underlay, in: .rect(cornerRadius: Measure.cardRadius))
      .contentShape(Rectangle())
    }.accessibilityLabel("Saved")
  }

  private var shortcuts: some View {
    let layout = size.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: Measure.gap))
      : AnyLayout(HStackLayout(spacing: Measure.gap))
    return layout {
      shortcut("Mail", symbol: "tray", colour: Ink.Figure.blue) { section = .mail }
      shortcut("Messages", symbol: "bubble.left.and.bubble.right", colour: Ink.Figure.teal, badge: unreadChats) {
        section = .messages
      }
      if m.connection != nil {
        shortcut("Notebook", symbol: "book.closed", colour: Ink.Figure.gold) { section = .notebook }
      }
    }
  }

  private func shortcut(_ title: String, symbol: String, colour: Color, badge: Int = 0, open: @escaping () -> Void) -> some View {
    Button(action: open) {
      LibraryCard(title: title, symbol: symbol, colour: colour)
        .overlay(alignment: .topTrailing) {
          if badge > 0 {
            Text(badge.formatted()).font(.caption.bold().monospacedDigit())
              .foregroundStyle(.white).padding(.horizontal, 6).frame(minHeight: 21)
              .background(Ink.danger, in: Capsule()).padding(Measure.gap)
          }
        }
    }.accessibilityLabel(title)
      .accessibilityValue(badge > 0 ? "\(badge) chats confirmed unread" : "")
  }

  private var diagnostics: some View {
    VStack(alignment: .leading, spacing: 0) {
      Divider().padding(.bottom, Measure.inset)
      DisclosureGroup("Utilities") {
        Button {
          answerLab = true
        } label: {
          Label("Answer Lab", systemImage: "rectangle.split.2x1")
            .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
            .contentShape(Rectangle())
        }.sheet(isPresented: $answerLab) {
          AnswerLab(connection: m.connection).preferredColorScheme(.dark)
        }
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

  private func load() async {
    guard let connection = m.connection else { return }
    let id = UUID()
    request = id
    async let counts: [String: Int]? = try? connection.fetch("conversations/unread")
    do {
      let result: [Item] = try await connection.fetch(
        "search", params: ["kind": "saved", "limit": "1", "offset": "0", "q": ""])
      guard !Task.isCancelled, request == id, m.connection == connection else { return }
      bookmarks = result
    } catch {
      guard !Task.isCancelled, request == id, m.connection == connection else { return }
      bookmarks = nil
    }
    let result = await counts
    guard !Task.isCancelled, request == id, m.connection == connection else { return }
    unreadChats = result?["chats"] ?? 0
  }
}
