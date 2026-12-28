import ParallaxLogic
import SwiftUI

struct ReadingPress: ButtonStyle {
  @Environment(\.reducedMotion) private var reduce
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background {
        RoundedRectangle(cornerRadius: Measure.artRadius)
          .fill(configuration.isPressed ? Ink.selectedTab : .clear)
          .padding(.horizontal, -Measure.tight)
      }
      .opacity(configuration.isPressed ? 0.76 : 1)
      .animation(Rhythm.change(reduce), value: configuration.isPressed)
  }
}

struct NotebookCard: View {
  let page: PageSummary
  let term: String
  @Environment(Session.self) private var session
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    let person = page.section == "People"
    let title = LibraryMarkdown.preview(page.title)
    let preview = LibraryMarkdown.preview(page.preview, matching: term)
    let tint = person ? Ink.Data.water : Ink.Figure.gold
    HStack(alignment: .top, spacing: Measure.inset) {
      if person {
        ContactAvatar(title: title, phone: nil, contactID: session.notebookLinks.cards[page.id])
      }
      VStack(alignment: .leading, spacing: Measure.gap) {
        HStack(alignment: .firstTextBaseline) {
          Text(verbatim: title).font(TypeStyle.readingRow).foregroundStyle(Ink.primary)
          Spacer(minLength: 0)
          Image(systemName: "chevron.right").glyph(11).foregroundStyle(tint).accessibilityHidden(true)
        }
        if !preview.isEmpty && preview != title {
          Text(verbatim: preview).font(TypeStyle.detail).lineSpacing(3)
            .foregroundStyle(Ink.passage).lineLimit(size.isAccessibilitySize ? 4 : 2)
        }
      }
    }
    .multilineTextAlignment(.leading)
    .padding(Measure.content)
    .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
    .background(LinearGradient(colors: [tint.opacity(0.08), Ink.underlay],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: .rect(cornerRadius: Measure.cardRadius))
    .contentShape(Rectangle()).accessibilityElement(children: .combine)
  }
}
