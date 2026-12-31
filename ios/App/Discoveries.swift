import ParallaxLogic
import SwiftUI

struct Shelf: Decodable, Sendable {
  let items: [Item]
  let opening: [[String]]?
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

private struct ExploreTopics: View {
  @Environment(Session.self) private var m
  @Environment(\.dismiss) private var dismiss
  @State private var topic = ""

  private var suggestions: [String] {
    var seen = Set<String>()
    return m.findings.compactMap { item -> String? in
      guard item.meta?.reading != "hidden", let title = item.meta?.topic,
        seen.insert(item.meta?.category ?? title).inserted else { return nil }
      switch item.meta?.category {
      case "book": return "Further reading after " + title
      case "festival": return "Recent short films selected by " + title
      case "restaurant": return "Signature dishes at " + title
      case "company": return "Engineering projects at " + title
      default: return "The story behind " + title
      }
    }.prefix(4).map { $0 }
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Measure.content) {
          TextField("A public topic to explore", text: $topic, axis: .vertical)
            .lineLimit(2...5).padding(Measure.content).tile()
          Text("Bok uses web search for this topic. Leave private details out.")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          if !suggestions.isEmpty {
            Text("From your discoveries").font(TypeStyle.headline)
            ForEach(suggestions, id: \.self) { idea in
              Button { topic = idea } label: {
                Label(idea, systemImage: "arrow.up.left").multilineTextAlignment(.leading)
                  .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
              }.foregroundStyle(Ink.Data.water)
            }
          }
        }.padding(Measure.gutter)
      }.navigationTitle("Explore a topic").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
            Button("Research") { m.research(trimmed); dismiss() }
              .disabled(!(2...300).contains(trimmed.unicodeScalars.count) || m.researching)
          }
        }
    }
  }
}

private enum ReadingState: String, CaseIterable {
  case unread, later, read, loved, hidden, all
  var label: String {
    switch self {
    case .unread: "Unread"
    case .read: "Read"
    case .later: "Later"
    case .loved: "Loved"
    case .hidden: "Hidden"
    case .all: "All articles"
    }
  }

  static func current(_ item: Item) -> Self {
    Self(rawValue: item.meta?.reading ?? "") ?? .unread
  }

  func includes(_ item: Item) -> Bool {
    let state = Self.current(item)
    if self == .loved { return item.meta?.loved == true && state != .hidden }
    return self == .all ? state != .hidden : state == self
  }

  // Reading status changes only on an explicit action.
  var options: [Self] { [.unread, .later, .hidden].filter { $0 != self } }
  var leading: Self { self == .unread ? .later : .unread }
  var trailing: Self { self == .hidden ? .later : .hidden }

  func action(from state: Self) -> (label: String, symbol: String) {
    switch self {
    case .unread: (state == .hidden ? "Restore to Unread" : "Mark as unread", "envelope")
    case .later: ("Read later", "clock")
    case .hidden: ("Hide from feed", "eye.slash")
    case .read: ("Mark as read", "checkmark.circle")
    case .loved: ("Love", "heart")
    case .all: ("All articles", "books.vertical")
    }
  }
}

@MainActor private struct ReadingActions {
  let state: ReadingState
  let updating: Bool
  let change: (ReadingState) -> Void

  @ViewBuilder var options: some View {
    ForEach(state.options, id: \.self) { next in
      let action = next.action(from: state)
      Button(action.label, systemImage: action.symbol) { change(next) }
        .disabled(updating)
    }
  }

  var menu: some View {
    Menu { options } label: {
      Image(systemName: "ellipsis").font(.body.weight(.medium))
        .frame(width: Measure.hit, height: Measure.hit).contentShape(Rectangle())
    }.disabled(updating).accessibilityLabel("Reading options")
      .accessibilityIdentifier("Reading options")
  }

  var finish: some View {
    let next: ReadingState = state == .read || state == .hidden ? .unread : .read
    let action = next.action(from: state)
    return Button { change(next) } label: {
      Label(action.label, systemImage: action.symbol)
        .font(TypeStyle.headline).frame(maxWidth: .infinity, minHeight: Measure.hit)
    }.buttonStyle(.bordered).tint(Ink.Data.water).disabled(updating)
      .accessibilityIdentifier(action.label)
  }
}

/// The menu, VoiceOver and swipe all wait for the same server acknowledgement.
private struct ReadingControls<Content: View>: View {
  @Environment(Session.self) private var m
  let item: Item
  var didRead: (() -> Void)? = nil
  @ViewBuilder let content: (ReadingActions) -> Content
  @State private var updating = false
  @State private var failed = false
  @State private var confirmed: ReadingState?

  var body: some View {
    let state = m.findings.first(where: { $0.id == item.id }).map(ReadingState.current)
      ?? confirmed ?? ReadingState.current(item)
    content(ReadingActions(state: state, updating: updating, change: change))
      .alert("Couldn’t update reading status", isPresented: $failed) { Button("OK") {} }
      .sensoryFeedback(Feedback.check, trigger: confirmed)
  }

  private func change(_ next: ReadingState) {
    guard !updating, next != .all, next != .loved else { return }
    guard let c = m.connection else { failed = true; return }
    updating = true
    Task {
      defer { updating = false }
      do {
        let _: [String: String] = try await c.fetch(
          "discoveries/" + item.id + "/" + next.rawValue, method: "POST", json: Data("{}".utf8))
        guard c == m.connection else { return }
        confirmed = next
        if let index = m.findings.firstIndex(where: { $0.id == item.id }) {
          m.findings[index].meta?.reading = next.rawValue
        }
        if next == .read { didRead?() }
      } catch { if c == m.connection { failed = true } }
    }
  }
}

/// A row can contain two independent articles. Accept horizontal intent only, so a
/// vertical gesture anywhere on either cover still belongs to the surrounding scroll view.
private struct CardSwipe: UIGestureRecognizerRepresentable {
  let moved: (CGFloat) -> Void
  let ended: (CGFloat) -> Void

  final class Direction: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
      guard let pan = gesture as? UIPanGestureRecognizer else { return false }
      let velocity = pan.velocity(in: nil)
      return abs(velocity.x) > 1.6 * abs(velocity.y)
    }
  }

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Direction { Direction() }

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let pan = UIPanGestureRecognizer()
    pan.maximumNumberOfTouches = 1
    pan.delegate = context.coordinator
    return pan
  }

  func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
    let x = pan.translation(in: nil).x
    switch pan.state {
    case .began, .changed: moved(x)
    case .ended: ended(x)
    case .cancelled, .failed: ended(0)
    default: break
    }
  }
}

private struct FeedCard: View {
  @Environment(\.reducedMotion) private var reduce
  @Environment(\.layoutDirection) private var direction
  @Environment(\.solidControls) private var solid
  @State private var offset: CGFloat = 0
  let item: Item
  let format: MagazineStory.Format
  let open: () -> Void

  private let threshold: CGFloat = 68
  private var leading: Bool { (offset > 0) == (direction == .leftToRight) }

  var body: some View {
    ReadingControls(item: item) { actions in
      Button(action: open) { MagazineStory(item: item, format: format) }
        .buttonStyle(ReadingPress())
        .accessibilityIdentifier("Open discovery")
        .accessibilityActions { actions.options }
        .overlay(alignment: .topTrailing) {
          actions.menu.foregroundStyle(Ink.primary)
            .background((solid ? Ink.canvas : Ink.canvas.opacity(0.82)), in: Circle().inset(by: 6))
            .padding(Measure.tight)
        }
        .offset(x: reduce ? 0 : offset)
        .overlay(alignment: leading ? .leading : .trailing) {
          if offset != 0 {
            let next = leading ? actions.state.leading : actions.state.trailing
            let color = next == .hidden ? Ink.Figure.rose : Ink.Data.water
            VStack(spacing: Measure.tight) {
              Image(systemName: next.action(from: actions.state).symbol)
              Text(next == .hidden ? "Hide" : next.label).font(TypeStyle.caption)
                .lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(width: threshold).frame(maxHeight: .infinity)
            .foregroundStyle(abs(offset) >= threshold ? Ink.canvas : color)
            .background(abs(offset) >= threshold ? color : Ink.surface)
            .opacity(min(1, abs(offset) / threshold))
            .accessibilityHidden(true).allowsHitTesting(false)
          }
        }
        .clipped()
        .gesture(CardSwipe { x in
          guard !actions.updating else { return }
          offset = min(threshold, max(-threshold, x))
        } ended: { x in
          if abs(x) >= threshold && offset != 0 {
            actions.change(leading ? actions.state.leading : actions.state.trailing)
          }
          withAnimation(Rhythm.tap(reduce)) { offset = 0 }
        })
    }
  }
}

private struct DiscoveryPhotos: View {
  let item: Item

  var body: some View {
    if let details = item.meta?.discovery {
      if !details.photos.isEmpty {
        ReplyGallery(items: details.photos, citations: [:], loadPhotos: true, credit: details.credits)
      } else if let request = item.publisherPreview {
        VenuePhoto(request: request, thumbnail: false).id(request)
      }
    }
  }
}

private enum ReadingOrder: String, CaseIterable {
  case magazine = "Magazine"
  case newest = "Newest"
  case priority = "For you"
  case oldest = "Oldest"

  func articles(_ items: [Item]) -> [Item] {
    // The server orders by latest activity. A stable sort preserves this order on ties.
    switch self {
    case .magazine, .newest: items
    case .oldest: Array(items.reversed())
    case .priority: items.sorted { ($0.meta?.priority ?? 0) > ($1.meta?.priority ?? 0) }
    }
  }
}

/// Measured in the content's coordinate space so a changing safe area never
/// becomes part of a bookmark. The frame table doesn't publish during scrolling.
private final class MagazineFrames {
  var frames = [String: CGRect]()
  var y: CGFloat = 0

  func mark(_ issue: inout Magazine) {
    guard y > 1, let row = issue.rows.first(where: {
      guard let first = $0.first, let frame = frames[first] else { return false }
      return frame.maxY > y + 1
    }), let first = row.first, let frame = frames[first], y >= frame.minY || first != issue.order.first
    else { issue.remember(nil); return }
    issue.remember(first, inset: y - frame.minY)
  }
}

struct DiscoveryFeed: View {
  @Environment(Session.self) private var m
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.scenePhase) private var phase
  @State private var selection = ""
  @State private var scope = ReadingState.unread
  @State private var order = ReadingOrder.magazine
  @State private var wide = true
  @State private var opened: String?
  @State private var sequence: [String] = []
  @State private var advanced: String?
  @State private var issue = Magazine()
  @State private var loaded = false
  @State private var frames = MagazineFrames()
  @State private var position = ScrollPosition()
  @State private var restoring = false
  @State private var bookmark = Magazine()
  @State private var jump = 0
  @State private var related: Item?

  private var curated: Bool { selection.isEmpty && scope == .unread && order == .magazine }
  private var selectionKey: String { selection + "|" + scope.rawValue + "|" + order.rawValue }

  private let categories = [
    ("book", "Books"), ("company", "Companies"), ("restaurant", "Restaurants"),
    ("travel", "Travel"), ("activity", "Activities"), ("essay", "Essays"),
    ("event", "Events"), ("festival", "Festivals"), ("film", "Films"),
    ("service", "Services"), ("technology", "Technology"),
    ("venue", "Venues"), ("workshop", "Workshops")
  ]

  private func persist() {
    guard curated, loaded else { return }
    bookmark = issue
    if let data = try? JSONEncoder().encode(issue) {
      UserDefaults.standard.set(data, forKey: "discoveryMagazine")
    }
  }

  private func remember() {
    guard !restoring, opened == nil, loaded else { return }
    frames.mark(&issue)
    persist()
  }

  private func update(_ live: [Item], reset: Bool = false) {
    guard !m.findings.isEmpty || loaded else { return }
    if !loaded, let data = UserDefaults.standard.data(forKey: "discoveryMagazine"),
      let stored = try? JSONDecoder().decode(Magazine.self, from: data) {
      bookmark = stored
    }
    let ids = live.map(\.id)
    let links = Dictionary(uniqueKeysWithValues: live.map {
      ($0.id, Set($0.meta?.discovery?.relatedProfiles?.map(\.id) ?? []))
    })
    let original = issue
    let load = !loaded || reset
    if load {
      issue = curated ? bookmark : Magazine()
      if curated && issue.cover == nil && issue.anchor == nil { issue = Magazine() }
    }
    issue.reconcile(ids, opening: curated ? m.magazineOpening : [], links: links)
    loaded = true
    if load || original.rows != issue.rows {
      persist()
      if opened == nil { resume() }
    }
  }

  private func resume() {
    restoring = true
    jump += 1
  }

  private func refresh(_ live: [Item]) {
    issue = Magazine(items: live.map(\.id), opening: curated ? m.magazineOpening : [])
    persist()
    resume()
  }

  var body: some View {
    let articles = m.findings.filter { selection.isEmpty || $0.meta?.category == selection }
    let visible = order.articles(articles.filter(scope.includes))
    let ids = visible.map(\.id)
    let pending = issue.arrivals(ids)
    let byID = Dictionary(uniqueKeysWithValues: m.findings.map { ($0.id, $0) })
    let members = Set(ids)
    let relationships = visible.map { $0.meta?.discovery?.relatedProfiles?.map(\.id) ?? [] }
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: Measure.inset) {
          statusMenu(articles, count: visible.count)
          Spacer(minLength: 0)
          categoryPicker
          sortMenu
        }.padding(.bottom, Measure.gap)
        if scope == .hidden {
          Text("Hidden articles stay out of the feed and All articles. Restore one to move it back to Unread.")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
        if visible.isEmpty { empty }
        ForEach(issue.rows, id: \.self) { group in
          let items = group.filter(members.contains).compactMap { byID[$0] }
          if let first = items.first {
            groupView(first, second: items.count == 2 ? items.last : nil, byID: byID)
              .padding(.vertical, Measure.gutter)
              .overlay(alignment: .bottom) { Divider() }
              .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("magazine")) } action: { frame in
                frames.frames[first.id] = frame
              }
          }
        }
      }
      .padding(.horizontal, Measure.gutter)
      .padding(.bottom, 32)
      .coordinateSpace(name: "magazine")
      .onGeometryChange(for: Bool.self) { $0.size.width >= 368 } action: { wide = $0 }
    }
    .scrollPosition($position)
    .onScrollGeometryChange(for: CGFloat.self) { max(0, $0.contentOffset.y + $0.contentInsets.top) }
      action: { _, y in frames.y = y }
    .onScrollPhaseChange { _, phase in
      if phase == .interacting { restoring = false }
      if phase == .idle { remember() }
    }
    .task(id: jump) {
      guard restoring else { return }
      // Wait for the real text metrics, including Dynamic Type. Artwork never
      // contributes intrinsic height or changes these frames when it finishes.
      for _ in 0..<12 {
        try? await Task.sleep(for: .milliseconds(16))
        guard !Task.isCancelled, restoring else { return }
        if let anchor = issue.anchor, let key = issue.rows.first(where: { $0.contains(anchor) })?.first {
          guard let frame = frames.frames[key] else { continue }
          position.scrollTo(y: max(0, frame.minY + min(issue.inset, frame.height - 1)))
        } else { position.scrollTo(edge: .top) }
        break
      }
      restoring = false
    }
    .onChange(of: selectionKey, initial: true) { _, _ in update(visible, reset: true) }
    .onChange(of: ids) { _, _ in update(visible) }
    .onChange(of: relationships) { _, _ in update(visible) }
    .onChange(of: phase) { _, value in if value != .active { remember() } }
    .onDisappear { remember() }
    .refreshable {
      await m.refresh()
      let latest = m.findings.filter { (selection.isEmpty || $0.meta?.category == selection) && scope.includes($0) }
      refresh(order.articles(latest))
    }
    .overlay(alignment: .top) {
      if loaded && !pending.isEmpty {
        Button {
          refresh(visible)
          if let first = issue.order.first(where: pending.contains), first != issue.cover {
            issue.remember(first)
            persist()
          }
        } label: {
          Label("\(pending.count) new", systemImage: "arrow.up")
            .font(TypeStyle.filter).padding(.horizontal, 12).frame(minHeight: Measure.hit)
        }
        .buttonStyle(.glassProminent).accessibilityIdentifier("New discoveries").padding(.top, 4)
      }
    }
    .navigationDestination(item: $opened) { id in
      ReadingSequence(start: id, order: sequence, scope: scope) { next in
        advanced = next
      }
    }
    .onChange(of: opened) { old, current in
      guard old != nil, current == nil else { return }
      update(visible)
      if let advanced, ids.contains(advanced) { issue.remember(advanced) }
      advanced = nil
      persist()
      resume()
    }
    .sheet(item: $related) { target in
      NavigationStack {
        if let item = m.findings.first(where: { $0.id == target.id && ReadingState.all.includes($0) }) {
          FindingPage(item: item).navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button("Close discovery", systemImage: "xmark") { related = nil }
              }
            }
        } else { ContentUnavailableView("Discovery unavailable", systemImage: "book.closed") }
      }.presentationDetents([.fraction(0.82), .large]).presentationDragIndicator(.visible)
    }
    .sensoryFeedback(Feedback.selection, trigger: scope)
    .sensoryFeedback(Feedback.selection, trigger: order)
  }

  @ViewBuilder private func groupView(_ first: Item, second: Item?, byID: [String: Item]) -> some View {
    if let second {
      VStack(alignment: .leading, spacing: Measure.inset) {
        Label(connection(first, second), systemImage: "link").font(TypeStyle.filter)
          .foregroundStyle(Ink.accent)
        let side = wide && size < .xxLarge
        let layout = side ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
          : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
        layout {
          card(first, format: .pair)
          card(second, format: .pair)
        }
      }
    } else {
      let format = MagazineStory.layout(first, cover: issue.cover == first.id)
      VStack(alignment: .leading, spacing: Measure.tight) {
        card(first, format: format)
        if scope != .hidden, first.meta?.restricted != true,
          let link = first.meta?.discovery?.relatedProfiles?.first,
          let target = byID[link.id], ReadingState.all.includes(target),
          target.meta?.restricted != true, target.meta?.blocked != true {
          Button { related = target } label: {
            Label(target.displayTitle, systemImage: "link")
              .font(TypeStyle.filter).frame(minHeight: Measure.hit)
          }.buttonStyle(.plain).foregroundStyle(Ink.accent)
            .accessibilityHint("Open related discovery")
        }
        if let sample = first.meta?.discovery?.technology?.samples.first(where: { $0.sample != nil }),
          first.meta?.restricted != true && first.meta?.blocked != true {
          SpeechExamples(samples: [sample], compact: true)
        }
      }
    }
  }

  private func connection(_ first: Item, _ second: Item) -> String {
    if first.meta?.category == "venue" || first.meta?.category == "restaurant" {
      let session = second.meta?.discovery?.guide?["sessions"].first
      return ["At " + first.displayTitle, session?.sessionDate(short: true), session?.time]
        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    switch first.meta?.discovery?.relatedProfiles?.first(where: { $0.id == second.id })?.role {
    case "maker", "product": return "Product and maker"
    case "alternative": return "Two approaches"
    default: return "Connected discoveries"
    }
  }

  private func card(_ item: Item, format: MagazineStory.Format) -> some View {
    FeedCard(item: item, format: format) {
      remember()
      sequence = issue.order
      opened = item.id
    }.frame(maxWidth: .infinity, alignment: .topLeading)
  }


  private func statusMenu(_ articles: [Item], count: Int) -> some View {
    Menu {
      Picker("Reading status", selection: $scope) {
        ForEach(ReadingState.allCases, id: \.self) { option in
          Text(option.label + "  ·  " + String(articles.filter(option.includes).count)).tag(option)
        }
      }
    } label: {
      HStack(spacing: Measure.gap) {
        Text(scope.label).font(TypeStyle.headline)
        Text(count.formatted()).foregroundStyle(Ink.secondary).monospacedDigit()
        Image(systemName: "chevron.down").font(.caption)
      }.frame(minHeight: Measure.hit)
    }.buttonStyle(.plain).accessibilityIdentifier("Reading status")
  }

  private var sortMenu: some View {
    Menu {
      Picker("Sort discoveries", selection: $order) {
        ForEach(ReadingOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }
    } label: {
      HStack(spacing: Measure.tight) {
        Image(systemName: "arrow.up.arrow.down")

      }
      .font(TypeStyle.filter).foregroundStyle(Ink.secondary)
      .frame(minWidth: Measure.hit, minHeight: Measure.hit)
    }.buttonStyle(.plain).accessibilityLabel("Sort discoveries")
      .accessibilityIdentifier("Sort discoveries").accessibilityValue(order.rawValue)
  }

  private var categoryPicker: some View {
    let available = Set(m.findings.filter(scope.includes).compactMap { $0.meta?.category })
    return Menu {
      Picker("Topics", selection: $selection) {
        Text("All topics").tag("")
        ForEach(categories.filter { available.contains($0.0) || selection == $0.0 }, id: \.0) {
          Text($0.1).tag($0.0).accessibilityIdentifier("Scope " + $0.1)
        }
      }
    } label: {
      HStack(spacing: 5) {
        if size < .xxLarge {
          Text(categories.first(where: { $0.0 == selection })?.1 ?? "All topics")
          Image(systemName: "chevron.down").font(.caption)
        } else { Image(systemName: "line.3.horizontal.decrease.circle") }
      }.font(TypeStyle.filter).frame(minWidth: Measure.hit, minHeight: Measure.hit)
    }.buttonStyle(.plain).accessibilityIdentifier("Topics")
      .accessibilityLabel(categories.first(where: { $0.0 == selection })?.1 ?? "All topics")
  }

  @ViewBuilder private var empty: some View {
    if m.findings.isEmpty {
      ContentUnavailableView("No discoveries yet", systemImage: "sparkle.magnifyingglass",
        description: Text("Use + to explore a topic. Research from messages and mail appears here too."))
    } else {
      ContentUnavailableView {
        Label(scope == .unread ? "You’re caught up" : "No articles here", systemImage: "books.vertical")
      } actions: {
        if selection.isEmpty && !m.findings.contains(where: ReadingState.all.includes) {
          Button("View hidden articles") { scope = .hidden }
        } else {
          Button("Browse all articles") { scope = .all; selection = "" }
        }
      }
    }
  }
}

struct DiscoveriesPage: View {
  @State private var exploring = false
  @Environment(Session.self) var m
  var body: some View {
    Group {
      if m.connection == nil {
        ScrollView {
          Text("Interactive example").font(TypeStyle.detail).foregroundStyle(Ink.secondary).padding(
            .top, 10)
          NavigationLink {
            ScrollView { TrainExample().padding(22) }
          } label: {
            HStack(spacing: 14) {
              Image(systemName: "tram.fill").glyph(21).foregroundStyle(Ink.accent).frame(
                width: 45, height: 45
              )
              .background(Ink.raised, in: .rect(cornerRadius: 12))
              Text(TrainExample.title).font(TypeStyle.label)
              Spacer()
              Image(systemName: "chevron.right").glyph(13).foregroundStyle(.secondary)
            }.padding(12).tile()
          }.accessibilityLabel(TrainExample.title)
        }.padding(20)
      } else {
        DiscoveryFeed()
          .safeAreaInset(edge: .top, spacing: 0) {
            if m.researching { WorkingLabel(title: "Checking sources. You can leave this page.") }
            if !m.researchNote.isEmpty { Text(m.researchNote).font(TypeStyle.detail).foregroundStyle(Ink.secondary) }
          }
      }
    }
      .toolbar {
        if m.connection != nil {
          ToolbarItem(placement: .topBarTrailing) {
            Button("Explore a topic", systemImage: "plus") { exploring = true }.disabled(m.researching)
          }
        }
      }
      .sheet(isPresented: $exploring) { ExploreTopics() }
  }
}

/// Keep a stable order while new arrivals and changes to the current scope update the shelf.
private struct ReadingSequence: View {
  @Environment(Session.self) private var m
  @Environment(\.dismiss) private var dismiss
  let start: String
  let order: [String]
  let scope: ReadingState
  let moved: (String) -> Void
  @State private var current: String?

  var body: some View {
    let id = current ?? start
    if let item = m.findings.first(where: { $0.id == id }) {
      let available = Set(m.findings.filter(scope.includes).map(\.id))
      let next = order.drop(while: { $0 != id }).dropFirst().first(where: available.contains)
      FindingPage(item: item, hasNext: next != nil, advance: {
        if let next { current = next; moved(next) } else { dismiss() }
      })
      .id(id)
      .navigationTitle(item.meta?.discovery?.hasReader != true ? "Discovery" : "")
      .navigationBarTitleDisplayMode(.inline)
    } else {
      ContentUnavailableView("Discovery unavailable", systemImage: "book.closed")
    }
  }
}

/// Observe a deliberate upward pull alongside native scrolling. Rubber-band
/// distance varies with the scroll view and may disappear before the phase ends.
private struct EndPull: UIGestureRecognizerRepresentable {
  let began: () -> Void
  let moved: (CGFloat) -> Void
  let finished: (Bool) -> Void

  final class Direction: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
      guard let pan = gesture as? UIPanGestureRecognizer else { return false }
      let velocity = pan.velocity(in: nil)
      return -velocity.y > 1.5 * abs(velocity.x)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
  }

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Direction { Direction() }

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let pan = UIPanGestureRecognizer()
    pan.maximumNumberOfTouches = 1
    pan.cancelsTouchesInView = false
    pan.delegate = context.coordinator
    return pan
  }

  func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
    switch pan.state {
    case .began: began()
    case .changed: moved(-pan.translation(in: nil).y)
    case .ended:
      moved(-pan.translation(in: nil).y)
      finished(true)
    case .cancelled, .failed: finished(false)
    default: break
    }
  }
}

private struct DiscoveryLove: View {
  @Environment(Session.self) private var m
  let item: Item
  @State private var loving = false
  @State private var loved: Bool?
  @State private var failed = false
  private var isLoved: Bool { loved ?? item.meta?.loved ?? false }

  var body: some View {
    Button(isLoved ? "Remove love" : "Love", systemImage: isLoved ? "heart.fill" : "heart") {
      toggleLove()
    }.disabled(loving).tint(isLoved ? .pink : Ink.primary)
      .accessibilityIdentifier("Love discovery")
      .sensoryFeedback(Feedback.confirm, trigger: loved)
      .alert("Couldn’t update Love", isPresented: $failed) { Button("OK") {} }
  }

  private func toggleLove() {
    guard let c = m.connection, !loving else { return }
    let next = !isLoved
    loving = true
    Task {
      defer { loving = false }
      do {
        let _: [String: String] = try await c.fetch(
          "discoveries/" + item.id + (next ? "/love" : "/unlove"), method: "POST", json: Data("{}".utf8))
        guard c == m.connection else { return }
        loved = next
        if let index = m.findings.firstIndex(where: { $0.id == item.id }) {
          m.findings[index].meta?.loved = next
        }
      } catch { if c == m.connection { failed = true } }
    }
  }
}

private struct RefreshQuestion: View {
  let item: Item
  let submit: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var focus = ""

  private var example: String {
    switch item.meta?.category {
    case "book": "Is there an illustrated edition?"
    case "restaurant": "What are the vegetarian options?"
    case "travel": "Where are the best views on the walk?"
    case "film": "Where can I watch it in the UK?"
    case "festival": "Which screenings have a director Q&A?"
    case "technology": "What works offline?"
    case "company": "What has the team launched recently?"
    case "workshop": "What do I need to bring?"
    case "service": "How far can I get on the free plan?"
    case "activity": "What pace do beginners run at?"
    case "venue": "What’s on at the weekend?"
    case "event": "Where exactly is the start?"
    case "essay": "What evidence challenges this argument?"
    default: "What has changed recently?"
    }
  }

  var body: some View {
    NavigationStack {
      let question = focus.trimmingCharacters(in: .whitespacesAndNewlines)
      ScrollView {
        VStack(alignment: .leading, spacing: Measure.content) {
          Text(verbatim: item.title).font(.system(.title3, design: .serif, weight: .medium))
          Text("What should Bok look for?").font(TypeStyle.label)
          TextField(example, text: $focus, axis: .vertical)
            .lineLimit(2...6).padding(Measure.content).tile()
            .accessibilityLabel("Optional research question")
          if question.unicodeScalars.count > 400 {
            Text("Keep the question to 400 characters.").font(TypeStyle.detail).foregroundStyle(Ink.Figure.gold)
          }
          Text("Leave blank for a general refresh. Bok uses web search to update this article. Keep personal details out of your question.")
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(Measure.gutter)
      }.navigationTitle("Research again").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Research") { dismiss(); submit(question) }
              .disabled(question.unicodeScalars.count > 400)
          }
        }
    }
  }
}

struct FindingPage: View {
  @Environment(Session.self) var m
  @Environment(\.dismiss) var dismiss
  let item: Item
  var changed: ((String) -> Void)? = nil
  var hasNext = false
  var advance: (() -> Void)? = nil
  @State private var pull = ReadingPull()
  @State private var atEnd = false
  @State private var refocusing = false
  @State private var visible = false
  @State private var checking = false
  @State private var outcome = ""
  @State private var saving = false
  @State private var saved = false
  @State private var note = ""
  @State private var reminder = false
  private var hasReader: Bool { item.meta?.discovery?.hasReader == true }
  private var kept: Bool { saved || item.meta?.state == "saved" }
  private var updated: Bool { item.meta?.updates?.isEmpty == false }
  private var latest: Item { m.findings.first(where: { $0.id == item.id }) ?? item }

  var body: some View {
    ReadingControls(item: item, didRead: { if visible { advance?() } }) { actions in
      let canFinish = advance != nil && (actions.state == .unread || actions.state == .later)
      ScrollView {
        VStack(alignment: .leading, spacing: Measure.gutter) {
          if !hasReader || updated {
            VStack(alignment: .leading, spacing: Measure.gap) {
              HStack(alignment: .firstTextBaseline, spacing: Measure.gap) {
                Label("Discovery", systemImage: "sparkle.magnifyingglass")
                  .foregroundStyle(Ink.Data.water)
                if !updated, let date = LibraryGroup.date(item.date) {
                  Text(date, format: .dateTime.day().month(.abbreviated).year())
                    .foregroundStyle(Ink.secondary)
                }
              }.font(TypeStyle.caption)
              latest.readingTitle.font(.system(.largeTitle, design: .serif).weight(.medium))
                .tracking(-0.5).accessibilityAddTraits(.isHeader)
              if !updated { latest.discoveryHook }
            }
          }
          DiscoveryReading(item: latest)
          if !note.isEmpty { Text(note).font(TypeStyle.caption) }
          if canFinish {
            finishButton(actions)
              .onScrollVisibilityChange(threshold: 0.9) { atEnd = $0 }
          } else if !hasReader { actions.finish }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(Measure.gutter)
      }
      .scrollBounceBehavior(.always, axes: .vertical)
      .onAppear { visible = true }
      .onDisappear { visible = false; pull = ReadingPull() }
      .gesture(EndPull {
        pull.begin(atEnd: atEnd && canFinish && visible && !actions.updating)
      } moved: { distance in
        pull.move(upward: distance)
      } finished: { completed in
        if pull.release(), completed, visible, canFinish, !actions.updating { actions.change(.read) }
      })
      .sensoryFeedback(Feedback.selection, trigger: pull.armed) { _, ready in ready }
      .overlay(alignment: .top) {
        if checking {
          WorkingLabel(title: "Checking sources…").padding(10).background(.regularMaterial, in: Capsule())
        }
      }
      .alert("Research", isPresented: Binding(get: { !outcome.isEmpty }, set: { if !$0 { outcome = "" } })) {
        Button("OK") {}
      } message: { Text(verbatim: outcome) }
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Menu("Reading options", systemImage: "ellipsis") {
            if actions.state != .read && actions.state != .hidden {
              Button("Mark as read", systemImage: "checkmark.circle") { actions.change(.read) }
            }
            actions.options
            if hasReader { Button("Remind me", systemImage: "bell") { reminder = true } }
            if actions.state != .hidden {
              Section {
                if latest.meta?.discovery?.photos.isEmpty != false {
                  Button("Find missing artwork", systemImage: "photo.badge.magnifyingglass") { research("artwork") }
                }
                Button("Research again", systemImage: "arrow.clockwise") { refocusing = true }
              }.disabled(m.researching)
            }
          }.disabled(actions.updating).accessibilityIdentifier("Reading options")
        }
        ToolbarItem(placement: .topBarTrailing) {
          DiscoveryLove(item: latest)
        }
        ToolbarItem(placement: .topBarTrailing) {
          Button(kept ? "Saved" : "Save", systemImage: kept ? "bookmark.fill" : "bookmark") {
            submit("saved")
          }.disabled(kept || saving)
        }
      }
      .sheet(isPresented: $refocusing) {
        RefreshQuestion(item: latest) { focus in research("article", focus: focus) }
          .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
      }
      .sheet(isPresented: $reminder) {
        ItemReminder(discovery: item.id, expanded: true)
          .padding(Measure.gutter).presentationDetents([.medium, .large])
          .presentationDragIndicator(.visible)
      }
      .sensoryFeedback(Feedback.confirm, trigger: saved)
    }
  }

  private func finishButton(_ actions: ReadingActions) -> some View {
    let title = hasNext ? "Read & next" : "Mark as read"
    return Button { actions.change(.read) } label: {
      VStack(spacing: Measure.tight) {
        Label(title, systemImage: pull.armed ? "checkmark.circle.fill" : "chevron.up")
          .font(TypeStyle.filter)
        Text(pull.armed ? "Release to mark as read" : "Tap or pull up")
          .font(TypeStyle.caption).accessibilityHidden(true)
      }
      .frame(maxWidth: .infinity, minHeight: Measure.hit)
      .contentShape(Rectangle())
    }.buttonStyle(.plain).foregroundStyle(pull.armed ? Ink.Data.water : Ink.secondary)
      .disabled(actions.updating).accessibilityIdentifier(title)
      .accessibilityHint(hasNext ? "Marks this article as read and opens the next one." : "Returns to the feed.")
  }

  private func research(_ scope: String, focus: String = "") {
    guard let c = m.connection, !m.researching else { return }
    checking = true
    m.researching = true
    m.researchNote = ""
    let account = m.account
    Task {
      defer {
        checking = false
        if account == m.account { m.researching = false }
      }
      do {
        struct Result: Decodable, Sendable { let found: Bool }
        let result: Result = try await c.fetch("discoveries/" + item.id + "/research",
          params: ["scope": scope], method: "POST", json: try JSONEncoder().encode(["focus": focus]))
        guard m.account == account else { return }
        await m.refresh()
        guard m.account == account else { return }
        if !result.found {
          outcome = scope == "artwork" ? "No matching artwork could be verified." : "Bok kept the original article."
        }
      } catch { if m.account == account { outcome = error.localizedDescription } }
      if !visible && account == m.account { m.researchNote = outcome }
    }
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
struct DiscoveryOrigin: View {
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
        guard let row, row.kind == "mail" || (row.kind == "message" && row.id == id)
        else { unavailable = true; return }
        original = row
      }
    }
  }
}

private extension Item {
  @ViewBuilder var discoveryHook: some View {
    if let hook = meta?.hook, !hook.isEmpty, hook != body, hook != title {
      Text(LibraryMarkdown.inline(hook)).tint(Ink.Data.water)
        .font(TypeStyle.body).foregroundStyle(Ink.passage).lineSpacing(3)
    }
  }
}

private struct DiscoverySources: View {
  let primary: String?
  let label: String
  let sources: [WebLink]

  private var references: [WebLink] {
    var links = sources
    if let primary, !links.contains(where: { $0.url == primary }) {
      links.insert(WebLink(url: primary, title: label), at: 0)
    }
    var seen = Set<URL>()
    return links.filter {
      guard let url = $0.destination else { return false }
      return seen.insert(url).inserted
    }
  }

  var body: some View {
    let links = references
    if !links.isEmpty {
      VStack(alignment: .leading, spacing: Measure.gap) {
        Text("Sources").font(TypeStyle.headline).accessibilityAddTraits(.isHeader)
        ForEach(links) { source in
          if let url = source.destination {
            Link(destination: url) {
              HStack(spacing: Measure.inset) {
                VStack(alignment: .leading, spacing: Measure.tight) {
                  if !source.title.isEmpty && source.title != source.url {
                    Text(verbatim: LibraryMarkdown.preview(source.title))
                      .font(TypeStyle.cardTitle).foregroundStyle(Ink.primary)
                  }
                  Text(verbatim: url.absoluteString)
                    .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
  }
}

/// Library bookmarks keep the same photos, references and editable follow-ups.
struct DiscoveryReading: View {
  @Environment(Session.self) private var m
  let item: Item
  @State private var showingContext = false
  @State private var showingOriginal = false
  private var research: DiscoveryDetails? { item.meta?.discovery }
  private var savedOrigin: Item? {
    guard item.kind == "saved", let origin = item.meta?.origin else { return nil }
    return m.findings.first { $0.id == origin }
  }

  var body: some View {
    let updates = savedOrigin?.meta?.updates ?? item.meta?.updates ?? []
    if !updates.isEmpty {
      ForEach(updates.indices, id: \.self) { index in
        update(updates[index])
        Divider()
      }
      DisclosureGroup(isExpanded: $showingOriginal) {
        VStack(alignment: .leading, spacing: Measure.content) {
          if research?.hasReader != true { item.discoveryHook }
          original
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, Measure.content)
      } label: {
        Text("Original article").font(TypeStyle.headline).frame(minHeight: Measure.hit)
      }.tint(Ink.Data.water).accessibilityIdentifier("Original article")
    }
    if research?.hasReader == true {
      if updates.isEmpty { original }
    } else {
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
      if updates.isEmpty { original }
      if let id = item.kind == "saved" ? item.meta?.origin : item.id {
        ItemReminder(discovery: id).tint(Ink.Data.water)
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
    if let savedOrigin {
      ReadingControls(item: savedOrigin) { $0.finish }
        .toolbar {
          ToolbarItem(placement: .topBarTrailing) { DiscoveryLove(item: savedOrigin) }
        }
    }
  }

  @ViewBuilder private var original: some View {
    if let research, research.guide != nil || research.company != nil || research.technology != nil
      || research.restaurant?.branches.isEmpty == false {
      ProfileReading(item: item, details: research, ask: ask)
    } else if let research, let book = research.book {
      BookReading(item: item, details: research, book: book, ask: ask)
    } else if let research, let festival = research.festival {
      FestivalReading(item: item, details: research, festival: festival, ask: ask)
    } else if let research, let film = research.film {
      FilmReading(item: item, details: research, film: film, ask: ask)
    } else if let research, let travel = research.travel, !travel.experiences.isEmpty {
      TravelReading(item: item, details: research, travel: travel, ask: ask)
    } else {
      DiscoveryPhotos(item: item)
      item.readingBody
      DiscoverySources(primary: item.meta?.link, label: item.meta?.publisher ?? item.source,
        sources: (research?.references ?? []).map { WebLink(url: $0.url, title: $0.title) })
    }
  }

  private func update(_ entry: DiscoveryUpdate) -> some View {
    VStack(alignment: .leading, spacing: Measure.content) {
      VStack(alignment: .leading, spacing: Measure.gap) {
        let day = LibraryGroup.date(entry.date)?.formatted(.dateTime.day().month(.wide).year())
          ?? entry.date
        Text("Updated \(day)").font(TypeStyle.filter).foregroundStyle(Ink.Data.water)
        if LibraryMarkdown.preview(entry.title) != item.displayTitle {
          Text(LibraryMarkdown.inline(entry.title)).font(TypeStyle.readingRow)
            .tint(Ink.Data.water).accessibilityAddTraits(.isHeader)
        }
      }
      if !entry.body.isEmpty && entry.body != entry.title { LibraryReading(entry.body) }
      DiscoverySources(primary: entry.link, label: URL(string: entry.link)?.host ?? "",
        sources: entry.sources)
    }.frame(maxWidth: .infinity, alignment: .leading)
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
