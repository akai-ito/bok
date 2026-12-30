import ParallaxLogic
import SwiftUI

struct FeatureReader: View {
  @Environment(Session.self) private var m
  let item: Item
  let edition: StoryEdition
  let chapters: [StoryEdition.Chapter]
  @State private var picture = 0
  private var selected: Int {
    let current = m.visit.chapters[item.id] ?? 0
    return chapters.indices.contains(current) ? current : 0
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.content) {
      if let checked = edition.checked {
        Text("Research · " + checked).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      }
      ScrollViewReader { proxy in
        ScrollView(.horizontal) {
          HStack(spacing: Measure.gap) {
            ForEach(chapters.indices, id: \.self) { index in
              Button {
                m.visit.chapters[item.id] = index
                m.visit.lastStory = item.id
                picture = 0
                proxy.scrollTo(index, anchor: .center)
              } label: {
                Text(verbatim: chapters[index].label)
                  .font(TypeStyle.filter).padding(.horizontal, Measure.content)
                  .padding(.vertical, Measure.gap)
                  .foregroundStyle(selected == index ? Ink.canvas : Ink.passage)
                  .background(selected == index ? Ink.primary : Ink.underlay, in: Capsule())
                  .frame(minHeight: Measure.hit).contentShape(Rectangle())
              }.buttonStyle(.plain).id(index)
                .accessibilityAddTraits(selected == index ? .isSelected : [])
                .accessibilityIdentifier("Chapter \(index)")
            }
          }
        }.scrollIndicators(.hidden)
          .onAppear { proxy.scrollTo(selected, anchor: .center) }
      }
      chapter(chapters[selected])
      if let links = edition.links, !links.isEmpty {
        DisclosureGroup("Sources and credits") {
          ForEach(links.indices, id: \.self) { i in
            link(links[i])
          }
        }.tint(Ink.Data.water)
      }
    }
  }

  @ViewBuilder private func link(_ entry: DiscoveryDetails.Reference) -> some View {
    if let url = URL(string: entry.url), AnswerMedia.webLink(url) {
      Link(destination: url) {
        Label(entry.title, systemImage: "arrow.up.right")
          .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
      }.font(TypeStyle.detail).multilineTextAlignment(.leading).tint(Ink.Data.water)
    }
  }

  @ViewBuilder private func chapter(_ part: StoryEdition.Chapter) -> some View {
    if let indices = part.images, !indices.isEmpty, let photos = edition.photos {
      let index = indices[picture % indices.count]
      if photos.indices.contains(index) {
        IssuePhoto(id: item.id, index: index, photo: photos[index], height: 215, detail: true)
      }
      if indices.count > 1 {
        Button("Next view · \(picture % indices.count + 1) of \(indices.count)", systemImage: "photo.stack") {
          picture = (picture + 1) % indices.count
        }.font(TypeStyle.filter).frame(minHeight: Measure.hit).tint(Ink.Data.water)
      }
    }
    if let title = part.title {
      Text(verbatim: title).font(.system(.title2, design: .serif)).accessibilityAddTraits(.isHeader)
    }
    if let points = part.path, !points.isEmpty {
      ParkTrace(points: points)
    }
    if let stops = part.stops {
      ForEach(stops.indices, id: \.self) { n in
        let stop = n.isMultiple(of: 2)
        HStack(spacing: Measure.inset) {
          Image(systemName: stop ? "circle.fill" : "arrow.down")
            .font(.caption).foregroundStyle(Ink.Data.water).frame(width: 17).accessibilityHidden(true)
          Text(verbatim: stops[n]).font(stop ? TypeStyle.headline : TypeStyle.detail)
            .foregroundStyle(stop ? Ink.primary : Ink.secondary)
        }
      }
    }
    LibraryReading(part.text)
    if let i = part.link, let links = edition.links, links.indices.contains(i) {
      link(links[i])
    }
    if let copies = part.copies { CopyExperiment(required: copies) }
  }
}

private struct ParkTrace: View {
  let points: [[Double]]
  var body: some View {
    VStack(alignment: .leading) {
      Canvas { context, size in
        let unit = size.width / 300
        var line = Path()
        for point in points where point.count == 2 {
          let p = CGPoint(x: point[0] * unit, y: point[1] * unit)
          if line.isEmpty { line.move(to: p) } else { line.addLine(to: p) }
        }
        context.stroke(line, with: .color(Ink.Data.water),
          style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        if let start = points.first, start.count == 2 {
          let point = CGPoint(x: start[0] * unit, y: start[1] * unit)
          context.fill(Path(ellipseIn: CGRect(x: point.x-5, y: point.y-5, width: 10, height: 10)),
            with: .color(Ink.Figure.gold))
        }
      }.aspectRatio(300.0 / 208.0, contentMode: .fit)
        .overlay(alignment: .topLeading) {
          Label("North", systemImage: "arrow.up").font(TypeStyle.caption).padding(Measure.inset)
        }.background(Ink.underlay, in: .rect(cornerRadius: Measure.inset))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The path leaves Ogwen Centre to the southeast, turns southwest, circles the lake and returns the same way.")
      Label("Ogwen Centre · start and finish", systemImage: "circle.fill").foregroundStyle(Ink.Figure.gold)
      Text("Park GPX · route overview only").foregroundStyle(Ink.secondary)
    }.font(TypeStyle.caption)
  }
}

private struct CopyExperiment: View {
  let required: Int
  @State private var offline = true
  @State private var wrote = false
  @State private var copied = false
  private var saved: Bool { wrote && (copied || required == 1) }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.content) {
      Label(saved ? "Saved" : wrote ? "Waiting for the second copy" : "Try a bookmark",
        systemImage: saved ? "bookmark.fill" : "bookmark").font(TypeStyle.headline)
      Label(wrote ? "Primary · written" : "Primary · ready", systemImage: "internaldrive")
      Label(offline ? "Replica · offline" : copied ? "Replica · written" : "Replica · ready",
        systemImage: offline ? "wifi.slash" : "externaldrive")
      Toggle("Replica online", isOn: Binding(get: { !offline }, set: { online in
        offline = !online
        if online && wrote { copied = true }
      }))
      Button(wrote ? "Reset example" : "Try saving") {
        wrote.toggle()
        copied = wrote && !offline
      }.buttonStyle(.bordered).tint(Ink.Data.water)
      Text("Illustration only. Your bookmarks stay unchanged.").font(TypeStyle.caption)
        .foregroundStyle(Ink.secondary)
    }.padding(Measure.content).tile()
  }
}
