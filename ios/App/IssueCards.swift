import ParallaxLogic
import SwiftUI

enum ColumnTreatment { case photo, pair, line, date, type, update }

struct IssuePhoto: View {
  @Environment(Session.self) private var session
  let id: String
  let index: Int
  let photo: StoryEdition.Photo
  let height: CGFloat
  var detail = false
  @State private var image: UIImage?
  @State private var failed = false
  @State private var retry = 0

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.tight) {
      if let image {
        Rectangle().fill(Ink.underlay).frame(height: height)
          .overlay {
            Image(uiImage: image).resizable().scaledToFill()
          }.clipShape(.rect(cornerRadius: Measure.inset))
          .accessibilityLabel(photo.caption)
        if detail {
          Text(photo.caption).font(TypeStyle.detail)
          HStack {
            if let url = URL(string: photo.url) { Link(photo.credit, destination: url) }
            if let url = URL(string: photo.license) { Link("Licence · cropped", destination: url) }
          }.font(TypeStyle.caption).tint(Ink.Data.water)
        } else {
          Text(photo.credit).font(.caption2).foregroundStyle(Ink.secondary)
        }
      } else if failed {
        if detail {
          Button("Retry photo", systemImage: "arrow.clockwise") { retry += 1 }
            .frame(minHeight: Measure.hit)
        }
      } else {
        RoundedRectangle(cornerRadius: Measure.inset).fill(Ink.underlay)
          .frame(height: height).accessibilityHidden(true)
      }
    }
    .task(id: "\(id):\(index):\(retry)") {
      image = nil
      failed = false
      guard let connection = session.connection else { failed = true; return }
      do {
        let request = try connection.request("discoveries/\(id)/photos/\(index)")
        let (bytes, response) = try await Connection.session.data(for: request)
        try connection.check(response)
        guard !Task.isCancelled, connection == session.connection else { return }
        image = UIImage(data: bytes)
        failed = image == nil
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}

struct IssueCard: View {
  @Environment(Session.self) private var m
  let item: Item
  let treatment: ColumnTreatment
  let fresh: Bool
  private var edition: StoryEdition? { item.meta?.edition }
  private var headline: String {
    if let update = item.meta?.updates?.first { return update.title }
    return edition?.headline ?? item.displayTitle
  }
  private var subtitle: String {
    LibraryMarkdown.preview(item.meta?.updates?.first?.body ?? edition?.subtitle ?? item.meta?.hook ?? "")
  }
  @State private var outside: UIImage?
  private var short: Bool { treatment == .pair || treatment == .line || treatment == .date }
  private var picture: Bool { treatment == .photo || treatment == .pair }
  private var tinted: Bool { treatment == .type || treatment == .update }
  private var ink: Color { item.meta?.category == "book" ? Ink.Figure.rose : Ink.Data.water }

  var body: some View {
    HStack(alignment: .top, spacing: Measure.inset) {
      if let day = edition?.event, treatment == .date, let date = LibraryGroup.date(day) {
        VStack {
          Text(date, format: .dateTime.day()).font(.system(.title2, design: .serif))
          Text(date, format: .dateTime.month(.abbreviated)).font(.caption.weight(.medium))
          Text(date, format: .dateTime.year()).font(.caption2)
        }.foregroundStyle(Ink.Data.water).frame(minWidth: 42)
      }
      VStack(alignment: .leading, spacing: Measure.gap) {
        if picture {
          if let first = edition?.photos?.first {
            IssuePhoto(id: item.id, index: 0, photo: first, height: short ? 90 : 170)
          } else if let outside {
            Rectangle().fill(Ink.underlay).frame(height: short ? 90 : 170)
              .overlay { Image(uiImage: outside).resizable().scaledToFill() }
              .clipShape(.rect(cornerRadius: Measure.inset)).accessibilityHidden(true)
            if let credit = item.meta?.discovery?.photos.first?.caption {
              Text(verbatim: credit).font(.caption2).foregroundStyle(Ink.secondary)
            }
          }
        }
        if let date = item.meta?.updates?.first?.date {
          Text("Updated · " + date).font(TypeStyle.caption).foregroundStyle(Ink.Data.water)
        } else if !short {
          Text(verbatim: edition?.kicker ?? item.meta?.topic ?? item.source)
            .font(.caption.weight(.medium)).tracking(0.6).foregroundStyle(ink)
        }
        Text(verbatim: headline)
          .font(.system(short ? .headline : .title, design: .serif).weight(.medium))
          .tracking(short ? -0.15 : -0.55).fixedSize(horizontal: false, vertical: true)
        if !subtitle.isEmpty && subtitle != headline {
          Text(verbatim: subtitle).font(short ? TypeStyle.detail : TypeStyle.body)
            .foregroundStyle(short ? Ink.secondary : Ink.passage)
            .fixedSize(horizontal: false, vertical: true)
        }
        if fresh || item.meta?.state == "saved" || m.visit.lastStory == item.id {
          HStack {
            if fresh { Text("New").foregroundStyle(Ink.Data.water) }
            if item.meta?.state == "saved" {
              Image(systemName: "bookmark.fill").accessibilityLabel("Saved")
            }
            if m.visit.lastStory == item.id, let i = m.visit.chapters[item.id],
              let parts = edition?.chapters, parts.indices.contains(i) {
              Text("Last open · " + parts[i].label)
            }
          }.font(TypeStyle.caption).foregroundStyle(Ink.secondary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(tinted ? Measure.content : 0)
    .background(tinted ? ink.opacity(0.115) : Color.clear, in: .rect(cornerRadius: Measure.inset))
    .frame(minHeight: Measure.hit, alignment: .leading)
    .contentShape(Rectangle()).multilineTextAlignment(.leading)
    .accessibilityElement(children: .combine)
    .task(id: picture) {
      guard picture, edition?.photos == nil, item.meta?.restricted != true,
        let url = item.meta?.discovery?.photos.first?.url else { return }
      outside = try? await PhotoRequest.load(url, preview: true)
    }
  }
}
