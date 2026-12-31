import ParallaxLogic
import SwiftUI

/// Each kind leads with a different decision. Sources and related discoveries
/// stay at the same depth across all six readers.
struct GuideReading: View {
  let item: Item
  let details: DiscoveryDetails
  let guide: GuideDetails
  @State private var photo: URL?
  @State private var showMap = false
  @State private var highlight = 0

  private var kind: String { item.meta?.category ?? "" }

  var body: some View {
    header
    switch kind {
    case "event": event
    case "activity": activity
    case "venue": venue
    case "workshop": workshop
    case "service": service
    case "essay": essay
    default: ReaderPassage(text: item.body)
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      Text(verbatim: item.title).font(.system(.title, design: .serif, weight: .medium))
        .tracking(-0.4).accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(kind.capitalized + " title")
      if let byline = guide.byline, !byline.isEmpty {
        Text(verbatim: byline).font(TypeStyle.label)
      }
      let line = [shortLabel, guide.published ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
      if !line.isEmpty {
        Text(verbatim: line).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
    }
  }

  private var shortLabel: String {
    guard kind == "event", let session = guide["sessions"].first, let time = session.time,
      let year = session.date?.prefix(4) else { return guide.label }
    return guide.label.components(separatedBy: " · ")
      .filter { !$0.contains(time) && !$0.contains(year) }.joined(separator: " · ")
  }

  @ViewBuilder private var gallery: some View {
    if !details.photos.isEmpty {
      VStack(alignment: .leading, spacing: Measure.gap) {
        DiscoveryGallery(photos: details.photos, credits: details.images, source: item.meta?.link,
          current: $photo, identifier: kind.capitalized + " gallery", showExpand: true, fit: kind == "service")
        if let image = details.images.first(where: { $0.url == (photo ?? details.photos.first?.url)?.absoluteString }),
          image.illustration == true, let source = image.source.flatMap(URL.init(string:)) {
          Link(destination: source) {
            let credit = [image.credit, source.host].compactMap { $0 }.filter { !$0.isEmpty }
            VStack(alignment: .leading, spacing: Measure.tight) {
              Text("Illustration · " + image.title).foregroundStyle(Ink.secondary)
              Label(credit.joined(separator: " · "), systemImage: "arrow.up.right")
            }.font(TypeStyle.caption).multilineTextAlignment(.leading).frame(minHeight: Measure.hit)
          }
        }
      }
    }
  }

  @ViewBuilder private var action: some View {
    if let step = guide.action {
      ReaderLink(title: step.title, raw: step.url, detail: step.detail)
    }
  }

  private func heading(_ title: String) -> some View {
    Text(title).font(TypeStyle.headline).accessibilityAddTraits(.isHeader)
  }

  @ViewBuilder private func location(_ title: String) -> some View {
    if let place = guide.place {
      ReaderRow(title: title, icon: "map", detail: place.title + "\n" + place.detail) { showMap = true }
        .sheet(isPresented: $showMap) {
          ReaderSheet(title: title) {
            ReaderLink(title: place.title, raw: place.url, detail: place.detail)
            PlaceMap(name: place.title, address: place.detail)
          }
        }
      Divider()
    }
  }

  private func section(_ key: String, _ title: String, _ icon: String, preview: Bool = true) -> some View {
    ProfileSection(title: title, symbol: icon, entries: guide[key],
      preview: preview ? guide[key].first?.title : nil)
  }

  @ViewBuilder private func dates(required: Bool = false) -> some View {
    let sessions = guide["sessions"]
    if !sessions.isEmpty {
      SessionChoices(sessions: sessions)
    } else if required {
      VStack(alignment: .leading, spacing: Measure.gap) {
        Label("Date unconfirmed", systemImage: "calendar.badge.exclamationmark")
          .font(TypeStyle.label).foregroundStyle(Ink.Figure.gold)
        if let gap = guide.gaps.first(where: { $0.localizedCaseInsensitiveContains("date") }) {
          Text(verbatim: gap).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }
      }
    }
  }

  @ViewBuilder private var event: some View {
    dates(required: true)
    gallery
    ReaderPassage(text: item.body)
    if !guide["schedule"].isEmpty {
      heading("On the day")
      GuideTimeline(entries: guide["schedule"])
    }
    VStack(spacing: 0) {
      Divider()
      location("Getting there")
      section("route", "Along the way", "point.topleft.down.to.point.bottomright.curvepath")
      section("entry", "Entry and practicalities", "ticket")
    }
    action
  }

  @ViewBuilder private var activity: some View {
    gallery
    ReaderPassage(text: item.body)
    if !guide["rhythm"].isEmpty {
      VStack(alignment: .leading, spacing: Measure.inset) {
        heading("When and how it runs")
        ForEach(guide["rhythm"].indices, id: \.self) { i in
          let fact = guide["rhythm"][i]
          ReaderLink(title: fact.title, raw: fact.url, detail: fact.detail)
        }
      }
    }
    dates()
    VStack(spacing: 0) {
      Divider()
      location("Where to meet")
      section("firstTime", "Your first visit", "figure.walk")
      section("practical", "Before you go", "backpack")
    }
    action
  }

  @ViewBuilder private var venue: some View {
    gallery
    ReaderPassage(text: item.body)
    let entries = guide["highlights"]
    if !entries.isEmpty {
      VStack(alignment: .leading, spacing: Measure.gap) {
        heading("Look for")
        ForEach(entries.indices, id: \.self) { i in
          let entry = entries[i]
          let selected = highlight == i
          Button {
            highlight = i
            if let image = details.images.first(where: { $0.source == entry.url }) {
              photo = URL(string: image.url)
            }
          } label: {
            HStack(alignment: .firstTextBaseline) {
              Text(verbatim: entry.title).font(.system(.title3, design: .serif, weight: .medium))
              Spacer()
              Image(systemName: selected ? "chevron.down" : "chevron.right").font(.footnote)
            }.frame(minHeight: Measure.hit).contentShape(Rectangle())
          }.buttonStyle(.plain).multilineTextAlignment(.leading)
            .foregroundStyle(selected ? Ink.Data.water : Ink.primary)
            .accessibilityAddTraits(selected ? .isSelected : [])
          if selected {
            ReaderPassage(text: entry.detail)
            ReaderLink(title: "Explore further", raw: entry.url)
          }
          Divider()
        }
      }
      .onChange(of: photo) { _, url in
        guard let url, let source = details.images.first(where: { $0.url == url.absoluteString })?.source,
          let index = entries.firstIndex(where: { $0.url == source }) else { return }
        highlight = index
      }
    }
    VStack(spacing: 0) {
      section("programme", "What’s on", "calendar")
      section("visit", "Hours and admission", "clock")
      location("Find the entrance")
    }
    action
  }

  @ViewBuilder private var workshop: some View {
    gallery
    ReaderPassage(text: item.body)
    dates(required: true)
    if !guide["syllabus"].isEmpty {
      heading("What you’ll explore")
      GuideTimeline(entries: guide["syllabus"], numbered: true)
    }
    VStack(spacing: 0) {
      Divider()
      section("requirements", "What you’ll need", "checklist")
      section("entry", "Fees and registration", "ticket")
      location("Where it takes place")
    }
    action
  }

  @ViewBuilder private var service: some View {
    ReaderPassage(text: item.body)
    gallery
    if !guide["steps"].isEmpty {
      Walkthrough(steps: guide["steps"], heading: "Try it step by step")
    }
    action
    if !guide["plans"].isEmpty {
      VStack(alignment: .leading, spacing: Measure.inset) {
        heading("What it costs")
        ForEach(guide["plans"].indices, id: \.self) { i in
          let plan = guide["plans"][i]
          Divider()
          ReaderLink(title: plan.title, raw: plan.url, detail: plan.detail)
        }
      }
    }
    VStack(spacing: 0) {
      Divider()
      section("limits", "Before you start", "info.circle")
      section("examples", "More to try", "arrow.triangle.branch")
    }
  }

  @ViewBuilder private var essay: some View {
    gallery
    ReaderPassage(text: item.body)
    ReaderLink(title: "Read the original", raw: item.meta?.link)
    Divider()
    ForEach(guide["argument"].indices, id: \.self) { i in
      let move = guide["argument"][i]
      VStack(alignment: .leading, spacing: Measure.gap) {
        Text(verbatim: move.title).font(.system(.title3, design: .serif, weight: .semibold))
          .accessibilityAddTraits(.isHeader)
        ReaderPassage(text: move.detail)
        if move.url != item.meta?.link { ReaderLink(title: "Source", raw: move.url) }
      }
    }
    if !guide["tension"].isEmpty {
      VStack(alignment: .leading, spacing: Measure.inset) {
        heading("An open question")
        ForEach(guide["tension"].indices, id: \.self) { i in
          let point = guide["tension"][i]
          ReaderLink(title: point.title, raw: point.url, detail: point.detail)
        }
      }
    }
    VStack(spacing: 0) {
      Divider()
      section("evidence", "Look at the evidence", "doc.text.magnifyingglass")
      section("further", "Read alongside", "books.vertical")
    }
  }
}

private struct SessionChoices: View {
  let sessions: [ProfileEntry]
  @State private var selection = "0"

  var body: some View {
    let session = sessions[Int(selection) ?? 0]
    VStack(alignment: .leading, spacing: Measure.gap) {
      if sessions.count > 1 {
        ScopeStrip(values: sessions.indices.map { i in
          let item = sessions[i]
          let sameDay = sessions.filter { $0.date == item.date }.count > 1
          return (String(i), item.sessionDate(short: true) + (sameDay ? " " + (item.time ?? item.title) : ""))
        }, selection: $selection)
      }
      VStack(alignment: .leading, spacing: Measure.tight) {
        Text(verbatim: session.sessionDate()).font(TypeStyle.headline)
        if let time = session.time {
          HStack(alignment: .firstTextBaseline, spacing: Measure.gap) {
            Text(verbatim: time).font(.system(.title, design: .rounded, weight: .medium)).monospacedDigit()
            Text("local time").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          }
        }
      }.accessibilityElement(children: .combine)
      ReaderLink(title: session.title, raw: session.url, detail: session.detail)
    }
  }
}

private struct GuideTimeline: View {
  let entries: [ProfileEntry]
  var numbered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(entries.indices, id: \.self) { i in
        let entry = entries[i]
        HStack(alignment: .top, spacing: Measure.inset) {
          VStack(spacing: 0) {
            if numbered {
              Text(String(i + 1)).font(TypeStyle.filter).frame(minWidth: 24, minHeight: 28)
            } else {
              Circle().fill(Ink.Data.water).frame(width: 8, height: 8).frame(height: 26)
            }
            if i != entries.count - 1 {
              Rectangle().fill(Ink.secondary.opacity(0.35)).frame(width: 1)
            }
          }.foregroundStyle(Ink.Data.water).accessibilityHidden(true)
          ReaderLink(title: entry.title, raw: entry.url, detail: entry.detail)
            .padding(.bottom, Measure.content)
        }.fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
