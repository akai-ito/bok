import ParallaxLogic
import SwiftUI

/// Freeze the edition for this visit. Arrivals can announce themselves, but only an
/// explicit refresh or another visit admits them into the current arrangement.
struct DiscoveryFeed: View {
  @Environment(Session.self) private var m
  @Environment(\.dynamicTypeSize) private var type
  @Environment(\.reducedMotion) private var reduce
  @State private var weeks: [Shelf] = []
  @State private var opened: String?
  @State private var other: Item?
  @State private var showingContents = false
  @State private var scope = ReadingState.unread
  @State private var explanation: String?
  @State private var fresh = Set<String>()
  @State private var wide = true
  @State private var undo: (item: Item, state: ReadingState)?
  @State private var busy = false
  @State private var loading = false
  @State private var problem = ""
  @State private var position: String?
  @State private var visited = Set<String>()
  @State private var jump: String?
  @State private var restoring = true

  private var rows: [Item] { weeks.flatMap(\.items) }
  private var index: [String: Item] { Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
  private var periods: [IssuePeriod] { weeks.first?.periods ?? [] }
  private var active: Set<String> { Set(rows.filter(scope.includes).map(\.id)) }
  private var arriving: Int {
    (m.issue?.items ?? []).filter { $0.date > m.visit.latest && ReadingState.unread.includes($0) }.count
  }
  private var newIDs: [String] {
    (weeks.first?.sections ?? []).flatMap(\.ids).filter { fresh.contains($0) && active.contains($0) }
  }
  private var nextPeriod: IssuePeriod? {
    let loaded = Set(weeks.compactMap(\.period))
    return periods.first { !loaded.contains($0.id) && ($0.counts[scope.rawValue] ?? 0) > 0 }
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: Measure.content) {
          status
          if weeks.isEmpty && m.issue == nil {
            if let warning = m.warning {
              ContentUnavailableView("Couldn’t load Discoveries", systemImage: "wifi.slash", description: Text(warning))
            } else { ProgressView().frame(maxWidth: .infinity) }
          } else if active.isEmpty && nextPeriod == nil && rows.isEmpty {
            ContentUnavailableView("No discoveries yet", systemImage: "sparkle.magnifyingglass",
              description: Text("Use + to explore a public topic."))
          } else {
            let records = index
            let visible = active
            ForEach(weeks, id: \.period) { week in
              weekBody(week, records, visible)
            }
            if let next = nextPeriod {
              Button("Earlier articles", systemImage: "arrow.down") {
                Task { await load(next.id) }
              }.task(id: next.id) { if problem.isEmpty { await load(next.id) } }
                .disabled(loading).frame(minHeight: Measure.hit)
            } else if active.isEmpty {
              Text(scope == .unread ? "You’re caught up" : "No articles here")
                .font(TypeStyle.headline).foregroundStyle(Ink.secondary)
            }
          }
          if loading { ProgressView().frame(maxWidth: .infinity) }
          if !problem.isEmpty {
            Text(problem).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          }
        }.scrollTargetLayout()
          .padding(.horizontal, Measure.gutter).padding(.bottom, 54)
          .onGeometryChange(for: Bool.self) { $0.size.width >= 320 } action: { wide = $0 }
      }
      .scrollPosition(id: $position, anchor: .top)
      .onChange(of: position) { _, new in
        if !restoring, scope == .unread, opened == nil, !showingContents, let new {
          m.visit.anchor = new
          m.visit.week = weeks.first { week in
            week.items.contains { $0.id == new } || new.hasPrefix((week.period ?? "") + "/")
          }?.period
        }
      }
      .onChange(of: jump) { _, target in
        if let target {
          withAnimation(reduce ? nil : .easeOut(duration: 0.24)) { proxy.scrollTo(target, anchor: .top) }
          jump = nil
        }
      }
      .refreshable { await m.refresh(); install() }
      .task(id: m.issue?.period) {
        guard weeks.isEmpty, m.issue != nil else { return }
        let anchor = m.visit.anchor, previous = m.visit.week
        install()
        if let previous, previous != weeks.first?.period, periods.contains(where: { $0.id == previous }) {
          await load(previous)
        }
        if let anchor { proxy.scrollTo(anchor, anchor: .top) }
        restoring = false
      }
    }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button("Contents", systemImage: "list.bullet") { showingContents = true }
          .accessibilityIdentifier("Discovery contents")
      }
    }
    .safeAreaInset(edge: .bottom) {
      if let undo {
        HStack {
          Text(verbatim: undo.item.meta?.edition?.headline ?? undo.item.displayTitle)
            .font(TypeStyle.detail).lineLimit(1)
          Spacer()
          Button("Undo") { Task { await restore(undo.item, undo.state) } }
            .disabled(busy).frame(minHeight: Measure.hit).tint(Ink.Data.water)
          Button("Dismiss", systemImage: "xmark") { self.undo = nil }
            .labelStyle(.iconOnly).frame(width: Measure.hit, height: Measure.hit)
        }.padding(.leading, Measure.content).background(.regularMaterial, in: Capsule())
          .padding(.horizontal, Measure.content)
      }
    }
    .sheet(isPresented: $showingContents) { contents }
    .navigationDestination(item: $opened) { id in
      if let item = index[id] ?? other {
        FindingPage(item: item, accepted: { prior, next in change(item, prior, next) })
          .navigationTitle("Discovery").navigationBarTitleDisplayMode(.inline)
      } else { ContentUnavailableView("Discovery unavailable", systemImage: "book.closed") }
    }
    .onChange(of: m.researching) { working, now in
      if working && !now && m.researchNote.isEmpty { install(); jump = "cover" }
    }
    .sensoryFeedback(Feedback.selection, trigger: scope)
  }

  @ViewBuilder private var status: some View {
    Color.clear.frame(height: 1).id("cover").accessibilityHidden(true)
    if m.researching { WorkingLabel(title: "Checking sources. You can leave this page.") }
    if !m.researchNote.isEmpty { Text(m.researchNote).font(TypeStyle.detail).foregroundStyle(Ink.secondary) }
    if let warning = m.warning, !weeks.isEmpty {
      Label(warning, systemImage: "wifi.slash").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
    }
    if scope != .unread {
      Button("Back to Discoveries", systemImage: "chevron.left") { select(.unread) }
        .frame(minHeight: Measure.hit).tint(Ink.Data.water)
      Text(scope.label).font(TypeStyle.readingTitle)
    } else if arriving > 0 {
      Button("Show \(arriving) new", systemImage: "arrow.up") { install(); jump = "cover" }
        .frame(minHeight: Measure.hit).tint(Ink.Data.water)
    } else if let first = newIDs.first {
      Button("\(newIDs.count) new", systemImage: "arrow.down") { jump = first }
        .frame(minHeight: Measure.hit).tint(Ink.Data.water)
    }
  }

  @ViewBuilder private func weekBody(_ week: Shelf, _ records: [String: Item], _ visible: Set<String>) -> some View {
    let prefix = (week.period ?? "") + "/"
    if week.period != weeks.first?.period, let period = week.period {
      Text(weekLabel(period)).font(TypeStyle.readingTitle).padding(.top, Measure.gutter).id(prefix)
    }
    let sections = week.sections ?? []
    ForEach(sections) { section in
      let key = prefix + section.key
      let ids = section.ids.filter { visible.contains($0) }
      if !ids.isEmpty || (scope == .unread && visited.contains(key)) {
        sectionTitle(key, section, ids)
          .id(key)
        if ids.isEmpty {
          Text("You’re caught up").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        } else {
          let paired = ids.count > 2 && wide && type < .xxLarge
          let partners = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            records[id]?.meta?.edition?.pair.map { (id, $0) }
          })
          let lines = section.rows(visible: visible, partners: partners, wide: paired)
          ForEach(lines, id: \.first) { line in
            HStack(alignment: .top, spacing: Measure.inset) {
              ForEach(line, id: \.self) { id in
                if let row = records[id] {
                  story(row, pair: line.count == 2, key: key)
                }
              }
            }.id(line.first ?? "").fixedSize(horizontal: false, vertical: true)
          }
        }
        if scope == .unread, let link = week.connection,
          let first = link.parts.first, section.ids.contains(first.id),
          link.parts.allSatisfy({ visible.contains($0.id) || records[$0.id] == nil }) {
          comparison(link)
        }
        Divider()
      }
    }
  }

  private func sectionTitle(_ key: String, _ section: IssueSection, _ ids: [String]) -> some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      HStack {
        Text(section.title.uppercased()).font(.caption.weight(.semibold)).tracking(1.6)
          .foregroundStyle(Ink.Data.water).accessibilityAddTraits(.isHeader)
        Spacer()
        if scope == .unread && !ids.isEmpty && !section.reason.isEmpty {
          Button(explanation == key ? "Close" : "Why this layout?") {
            explanation = explanation == key ? nil : key
          }.font(TypeStyle.caption).foregroundStyle(Ink.secondary).frame(minHeight: Measure.hit)
        }
      }
      if explanation == key && !ids.isEmpty {
        Text(section.reason).font(TypeStyle.detail).foregroundStyle(Ink.passage)
          .padding(Measure.content).tile()
      }
    }
  }

  private func story(_ item: Item, pair: Bool, key: String) -> some View {
    let form = item.meta?.edition?.style
    let style: ColumnTreatment = scope != .unread ? .line : pair ? .pair :
      form == "photo" ? .photo : form == "type" ? .type : form == "update" ? .update :
      form == "date" ? .date : .line
    return FeedCard(item: item, treatment: style, fresh: scope == .unread && fresh.contains(item.id),
      accepted: { prior, next in
        visited.insert(key)
        change(item, prior, next)
      }, open: {
        visited.insert(key)
        m.visit.lastStory = item.id
        opened = item.id
      })
      .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  private func comparison(_ link: IssueConnection) -> some View {
    VStack(alignment: .leading, spacing: Measure.inset) {
      Label("Read together", systemImage: "link").font(TypeStyle.filter).foregroundStyle(Ink.Data.water)
      Text(link.question).font(.system(.title2, design: .serif))
      ForEach(link.parts) { part in
        Divider()
        Button {
          if index[part.id] != nil { opened = part.id }
          else { Task { await openEarlier(part.id) } }
        } label: {
          VStack(alignment: .leading, spacing: Measure.gap) {
            Text(verbatim: part.title).font(TypeStyle.headline)
            Text(verbatim: part.quote).font(TypeStyle.detail).foregroundStyle(Ink.passage)
            Label(part.source, systemImage: "arrow.up.right").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
          }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(ReadingPress())
      }
    }.padding(Measure.content).background(Ink.Data.water.opacity(0.08), in: .rect(cornerRadius: Measure.cardRadius))
  }

  private var contents: some View {
    NavigationStack {
      List {
        if arriving > 0 {
          Button("Show \(arriving) new") { install(); select(.unread) }
        }
        if scope == .unread, !newIDs.isEmpty {
          Section("New since your last visit") {
            ForEach(newIDs, id: \.self) { id in
              Button(index[id]?.displayTitle ?? "New story") {
                showingContents = false
                jump = id
              }
            }
          }
        }
        Section("Jump to a section") {
          ForEach(weeks.first?.sections ?? []) { section in
            let n = section.ids.filter { active.contains($0) }.count
            Button {
              showingContents = false
              if n == 0 { select(.read) }
              jump = (weeks.first?.period ?? "") + "/" + section.key
            } label: {
              HStack {
                Text(section.title)
                Spacer()
                Text(n == 0 ? "Caught up" : "\(n)").foregroundStyle(Ink.secondary)
              }
            }.disabled(n == 0 && !section.ids.contains(where: { index[$0].map(ReadingState.read.includes) == true }))
          }
        }
        Section("Reading") {
          ForEach(ReadingState.allCases, id: \.self) { state in
            Button {
              select(state)
            } label: {
              HStack {
                Text(state.label)
                Spacer()
                Text(total(state).formatted()).foregroundStyle(Ink.secondary)
                if state == scope { Image(systemName: "checkmark") }
              }
            }.accessibilityIdentifier("Issue " + state.rawValue)
          }
        }
        if periods.count > 1 {
          Section("Earlier editions") {
            ForEach(periods.dropFirst()) { week in
              Button(weekLabel(week.id)) {
                showingContents = false
                Task { await load(week.id); jump = week.id + "/" }
              }
            }
          }
        }
      }.navigationTitle("Contents").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingContents = false } } }
    }.presentationDragIndicator(.visible)
  }

  private func weekLabel(_ value: String) -> String {
    guard let d = LibraryGroup.date(value) else { return value }
    return "Week of " + d.formatted(.dateTime.day().month(.wide).year())
  }

  private func total(_ state: ReadingState) -> Int {
    let loaded = Set(weeks.compactMap(\.period))
    return rows.filter(state.includes).count + periods.filter { !loaded.contains($0.id) }
      .reduce(0) { $0 + ($1.counts[state.rawValue] ?? 0) }
  }

  private func select(_ state: ReadingState) {
    scope = state
    showingContents = false
    explanation = nil
    jump = "cover"
  }

  private func install() {
    guard var first = m.issue else { return }
    first.items = m.findings
    weeks = [first]
    visited.removeAll()
    problem = ""
    let versions = Dictionary(uniqueKeysWithValues: first.items.map { ($0.id, $0.date) })
    fresh.formUnion(m.visit.arrive(versions))
  }

  private func load(_ period: String) async {
    guard !loading, !weeks.contains(where: { $0.period == period }), let c = m.connection else { return }
    loading = true
    defer { loading = false }
    do {
      let page: Shelf = try await c.fetch("discoveries/editions/" + period)
      guard c == m.connection, !Task.isCancelled else { return }
      weeks.append(page)
      weeks.sort { ($0.period ?? "") > ($1.period ?? "") }
      problem = ""
    } catch { if !Task.isCancelled { problem = error.localizedDescription } }
  }

  private func openEarlier(_ id: String) async {
    guard let c = m.connection else { return }
    do {
      let row: Item = try await c.fetch("records/" + id)
      guard c == m.connection, row.id == id, row.kind == "discovery",
        ReadingState.unread.includes(row) else { return }
      other = row
      opened = id
    } catch { problem = error.localizedDescription }
  }

  private func change(_ item: Item, _ prior: ReadingState, _ next: ReadingState) {
    for w in weeks.indices {
      if let j = weeks[w].items.firstIndex(where: { $0.id == item.id }) {
        weeks[w].items[j].meta?.reading = next.rawValue
      }
    }
    if let j = m.findings.firstIndex(where: { $0.id == item.id }) {
      m.findings[j].meta?.reading = next.rawValue
    }
    undo = (item, prior)
    explanation = nil
  }

  private func restore(_ item: Item, _ state: ReadingState) async {
    guard let c = m.connection, !busy else { return }
    busy = true
    defer { busy = false }
    do {
      let _: [String: String] = try await c.fetch("discoveries/" + item.id + "/" + state.rawValue,
        method: "POST", json: Data("{}".utf8))
      guard c == m.connection else { return }
      change(item, state, state)
      undo = nil
    } catch { problem = error.localizedDescription }
  }
}
