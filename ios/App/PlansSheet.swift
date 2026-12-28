import ParallaxLogic
import SwiftUI

struct PlansSheet: View {
  @Environment(Session.self) private var model
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var open
  @State private var today = Calendar.current.startOfDay(for: .now)
  @State private var days: [Date: [CalendarEntry]] = [:]
  @State private var start: Date?
  @State private var end: Date?
  @State private var note = ""
  @State private var loading = false
  @State private var earlier = false
  @State private var now = Date()
  @State private var calendarError = false
  private var cal: Calendar { Calendar(identifier: .gregorian) }
  private var sections: [Date] {
    let tomorrow = cal.date(byAdding: .day, value: 1, to: today)!
    return Set(days.keys).union([today, tomorrow]).filter { earlier || $0 >= today }.sorted()
  }
  var body: some View {
    NavigationStack {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
            if loading && !days.isEmpty && end == nil {
              WorkingLabel(title: "Updating recent plans").padding(.vertical, Measure.inset)
            }
            if start != nil
              && (!earlier || start! > cal.date(byAdding: .day, value: -90, to: today)!)
            {
              Button("Earlier plans", systemImage: "chevron.up") {
                earlier = true
                Task {
                  await load(before: true)
                  proxy.scrollTo(today, anchor: .top)
                }
              }.font(TypeStyle.detail).frame(minHeight: Measure.hit).disabled(loading)
            }
            if end != nil || !days.isEmpty {
              ForEach(sections, id: \.self) { day in
                let entries = days[day] ?? []
                let visible = entries.filter { entry in
                  earlier || day != today || entry.item.date.count == 10
                    || (entry.end ?? entry.start) >= now
                }
                Section {
                  if visible.isEmpty {
                    Text("No plans").font(TypeStyle.detail).foregroundStyle(Ink.secondary).padding(
                      .vertical, 8)
                  }
                  ForEach(visible) { entry in
                    let row = AgendaLine(
                      title: entry.item.title, time: entry.time, location: entry.location,
                      tentative: entry.tentative, overlap: overlap(entry, in: visible, on: day),
                      current: entry.item.date.count != 10 && entry.start <= now
                        && now < (entry.end ?? entry.start))
                    if entry.item.meta?.uid != nil {
                      CalendarLink(item: entry.item) { row }
                    } else {
                      NavigationLink {
                        ItemPage(item: entry.item)
                      } label: {
                        row
                      }.buttonStyle(.plain)
                    }
                    if let change = entry.item.meta?.change {
                      Text(change).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
                    }
                    Divider()
                  }
                } header: {
                  HStack {
                    Text(
                      day == today
                        ? "Today"
                        : cal.isDateInTomorrow(day)
                          ? "Tomorrow" : day.formatted(.dateTime.weekday(.wide))
                    ).font(TypeStyle.headline)
                    Spacer()
                    Text(day.formatted(.dateTime.day().month())).font(TypeStyle.detail)
                      .foregroundStyle(Ink.secondary)
                  }.padding(.vertical, 12).background(Ink.canvas).id(day)
                }
              }
            }
            if !note.isEmpty {
              Text(note).font(TypeStyle.detail).foregroundStyle(Ink.warning)
              Button("Retry") {
                Task { await load(before: earlier && end != nil && failedPrevious) }
              }.frame(minHeight: 44)
            } else if loading {
              ProgressView().frame(maxWidth: .infinity, minHeight: 55)
            } else if let end, end < cal.date(byAdding: .year, value: 1, to: today)! {
              Button("Later plans") { Task { await load() } }.frame(minHeight: 50).onAppear {
                Task { await load() }
              }
            }
          }.padding(.horizontal, Measure.gutter).padding(.bottom, 32)
        }.refreshable { await refresh() }
          .toolbar {
            ToolbarItem(placement: .topBarLeading) {
              Button("Open Calendar", systemImage: "arrow.up.right") {
                if let url = URL(string: "calshow:\(Int(today.timeIntervalSinceReferenceDate))") {
                  open(url) { ok in calendarError = !ok }
                }
              }
            }
            if earlier {
              ToolbarItem(placement: .bottomBar) {
                Button("Today") {
                  earlier = false
                  proxy.scrollTo(today, anchor: .top)
                }
              }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
          }
      }.background(Ink.canvas).navigationTitle("Upcoming").navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Ink.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .alert("Calendar couldn’t open on this iPhone.", isPresented: $calendarError) {
          Button("OK") {}
        }
    }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
      .task(id: model.account) { await refresh() }
  }
  @State private var failedPrevious = false
  private func refresh() async {
    guard !loading else { return }
    today = cal.startOfDay(for: .now)
    now = .now
    if let cached = model.recentPlans, cached.day == today, now.timeIntervalSince(cached.refreshed) < 300 {
      days = cached.entries
    } else { days = [:] }
    start = nil
    end = nil
    earlier = false
    await load()
  }
  private func load(before: Bool = false) async {
    guard !loading else { return }
    loading = true
    defer { loading = false }
    note = ""
    let first = cal.date(
      byAdding: .day, value: before ? -90 : 0, to: before ? start ?? today : end ?? today)!
    let window = HealthWindow(.quarter, through: cal.date(byAdding: .day, value: 89, to: first)!)
    do {
      let index = try await CalendarIndex.load(window, from: model.connection)
      try Task.checkCancellation()
      if end == nil { days = [:] }
      for (day, row) in index.days where !row.events.isEmpty {
        days[day] = row.events.sorted { $0.start < $1.start }
      }
      if end == nil { model.recentPlans = (today, .now, days) }
      start = min(start ?? first, first)
      end = max(end ?? window.end, window.end)
    } catch {
      if !Task.isCancelled {
        if end == nil { days = [:]; model.recentPlans = nil }
        note = error.localizedDescription
        failedPrevious = before
      }
    }
  }
  private func overlap(_ entry: CalendarEntry, in list: [CalendarEntry], on date: Date) -> Int {
    guard !entry.cancelled, let day = cal.dateInterval(of: .day, for: date), let end = entry.end, end > entry.start,
      entry.item.date.count != 10
    else { return 0 }
    return list.compactMap { other -> Int? in
      guard !other.cancelled, entry.id != other.id, other.item.date.count != 10, let stop = other.end,
        stop > other.start
      else { return nil }
      return overlapMinutes(
        .init(start: entry.start, end: end), .init(start: other.start, end: stop), on: day)
    }.max() ?? 0
  }
}
