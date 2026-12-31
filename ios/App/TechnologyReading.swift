import ParallaxLogic
import SwiftUI

struct TechnologyReading: View {
  let item: Item
  let details: DiscoveryDetails
  let tool: TechnologyDetails
  let targets: [ProfileDestination]
  let open: (Item) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.tight) {
      Text(verbatim: item.title).font(.system(.largeTitle, design: .serif, weight: .medium))
        .tracking(-0.5).accessibilityAddTraits(.isHeader).accessibilityIdentifier("Technology title")
      if let maker = targets.first(where: { $0.link.role == "maker" }) {
        Button { open(maker.item) } label: {
          HStack(spacing: Measure.gap) {
            Text("By " + maker.item.title)
            Image(systemName: "chevron.up").font(.caption)
          }.font(TypeStyle.cardTitle).frame(minHeight: Measure.hit)
        }.accessibilityIdentifier("Open maker discovery")
          .accessibilityHint("Opens the company article here")
      } else if let maker = tool.maker {
        ReaderLink(title: maker.title, raw: maker.url)
      }
      if !tool.label.isEmpty {
        Text(verbatim: tool.label).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
    }
    if !tool.samples.compactMap(\.sample).isEmpty {
      SpeechExamples(samples: tool.samples)
    }
    ProfileGallery(item: item, details: details, entries: tool.examples)
    ReaderPassage(text: item.body)
    if let demo = tool.demo {
      ReaderLink(title: demo.title, raw: demo.url, detail: demo.detail)
    }
    if !tool.steps.isEmpty { Walkthrough(steps: tool.steps) }
    if let finding = tool.finding { ProfileFinding(entry: finding) }
    VStack(spacing: 0) {
      Divider()
      ProfileSection(title: "Examples", symbol: "rectangle.stack", entries: tool.examples)
      ProfileSection(title: "Cost and requirements", symbol: "slider.horizontal.3",
        entries: tool.options, preview: tool.edition)
      ProfileSection(title: "Alternatives", symbol: "arrow.left.arrow.right", entries: tool.alternatives,
        preview: tool.alternatives.map(\.title).joined(separator: " · "))
      ProfileSection(title: "Related technology", symbol: "link", entries: tool.connections)
    }
  }
}

struct Walkthrough: View {
  let steps: [ProfileEntry]
  var heading = "How it works"
  @State private var active = 0
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      Text(heading).font(TypeStyle.headline).accessibilityAddTraits(.isHeader)
      ForEach(steps.indices, id: \.self) { index in
        let step = steps[index]
        let selected = index == active
        HStack(alignment: .top, spacing: Measure.inset) {
          VStack(spacing: 0) {
            Text(String(index + 1)).font(TypeStyle.filter)
              .foregroundStyle(selected ? Ink.canvas : Ink.primary)
              .frame(minWidth: 30, minHeight: 30)
              .background(selected ? Ink.Data.water : Ink.underlay, in: Circle())
              .padding(.vertical, 7)
            if index < steps.count - 1 { Rectangle().fill(Ink.secondary.opacity(0.35)).frame(width: 1) }
          }.accessibilityHidden(true)
          VStack(alignment: .leading, spacing: Measure.tight) {
            Button {
              withAnimation(reduce ? nil : .easeInOut(duration: 0.18)) { active = index }
            } label: {
              Text(verbatim: step.title).frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }.font(TypeStyle.label).foregroundStyle(selected ? Ink.Data.water : Ink.primary)
              .accessibilityLabel("Step \(index + 1), " + step.title)
              .accessibilityAddTraits(selected ? .isSelected : [])
              .accessibilityIdentifier("Walkthrough step")
            if selected {
              ReaderPassage(text: step.detail)
              if let url = URL(string: step.url), AnswerMedia.canEmbed(url) {
                Link(destination: url) {
                  Label(url.host ?? "Source", systemImage: "arrow.up.right")
                    .font(TypeStyle.caption).frame(minHeight: Measure.hit)
                }
              }
            }
          }
        }.fixedSize(horizontal: false, vertical: true)
      }
    }.sensoryFeedback(Feedback.selection, trigger: active)
  }
}
