import ParallaxLogic
import SwiftUI

struct ReaderSheet<Content: View>: View {
  let title: String
  var large = false
  @ViewBuilder var content: () -> Content
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var size

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Measure.content) { content() }
          .frame(maxWidth: .infinity, alignment: .leading).padding(Measure.gutter)
      }
      .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done", systemImage: "checkmark") { dismiss() }
        }
      }
    }.presentationDetents(large || size.isAccessibilitySize ? [.large] : [.medium, .large])
      .presentationDragIndicator(.visible).tint(Ink.Data.water)
  }
}

struct ReaderLink: View {
  let title: String
  let raw: String?
  var detail: String?
  var body: some View {
    if let raw, let url = URL(string: raw), AnswerMedia.canEmbed(url) {
      Link(destination: url) {
        HStack(spacing: Measure.inset) {
          VStack(alignment: .leading, spacing: Measure.tight) {
            Text(verbatim: title).font(TypeStyle.label)
            if let detail, !detail.isEmpty {
              Text(verbatim: detail).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            }
          }
          Spacer(minLength: Measure.tight)
          Image(systemName: "arrow.up.right").font(.footnote)
        }.frame(minHeight: Measure.hit).contentShape(Rectangle())
      }.multilineTextAlignment(.leading).accessibilityHint(url.host ?? "")
    }
  }
}

struct ReaderRow: View {
  let title: String
  let icon: String
  var detail: String?
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: Measure.inset) {
        Image(systemName: icon).foregroundStyle(Ink.Data.water)
          .frame(width: 24).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Measure.tight) {
          Text(verbatim: title).font(TypeStyle.body)
          if let detail, !detail.isEmpty {
            Text(verbatim: detail).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          }
        }.padding(.vertical, Measure.inset)
        Spacer(minLength: Measure.tight)
        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Ink.secondary)
      }.frame(minHeight: 54).contentShape(Rectangle())
    }.buttonStyle(.plain).multilineTextAlignment(.leading).accessibilityIdentifier(title)
  }
}

struct ReaderPassage: View {
  let text: String
  var body: some View {
    if !text.isEmpty {
      Text(verbatim: text).font(.system(.body, design: .serif)).lineSpacing(4)
        .foregroundStyle(Ink.passage).textSelection(.enabled)
    }
  }
}

struct DiscoveryNotes: View {
  let item: Item
  let details: DiscoveryDetails
  let checked: String
  let gaps: [String]
  let ask: (String) -> Void
  private enum Panel: String, Identifiable {
    case sources = "Sources", why = "Why this?", ask = "Ask Bok"
    var id: String { rawValue }
  }
  @State private var panel: Panel?
  @State private var question: String?

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Measure.content) { tools }.fixedSize(horizontal: true, vertical: false)
      VStack(alignment: .leading, spacing: 0) { tools }
    }
    .sheet(item: $panel, onDismiss: {
      if let question { self.question = nil; ask(question) }
    }) { page in
      ReaderSheet(title: page.rawValue) { contents(page) }
    }
  }

  @ViewBuilder private var tools: some View {
    tool(.sources)
    if item.meta?.why?.isEmpty == false || !details.origins.isEmpty { tool(.why) }
    tool(.ask)
  }

  private func tool(_ page: Panel) -> some View {
    Button { panel = page } label: {
      Text(page.rawValue).font(TypeStyle.filter).frame(minHeight: Measure.hit)
        .foregroundStyle(page == .ask ? Ink.Data.water : Ink.secondary).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }

  @ViewBuilder private func contents(_ page: Panel) -> some View {
    switch page {
    case .sources:
      if let date = LibraryGroup.date(checked) {
        Text("Checked " + date.formatted(date: .long, time: .omitted))
          .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
      if !gaps.isEmpty {
        DisclosureGroup("What Bok couldn’t verify") {
          VStack(alignment: .leading, spacing: Measure.gap) {
            ForEach(gaps.indices, id: \.self) { i in Text(verbatim: gaps[i]) }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, Measure.inset)
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }.frame(minHeight: Measure.hit)
      }
      ReaderLink(title: item.meta?.publisher ?? item.source, raw: item.meta?.link)
      ForEach(details.references.indices, id: \.self) { i in
        ReaderLink(title: details.references[i].title, raw: details.references[i].url)
      }
      ForEach(details.images.indices, id: \.self) { i in
        ReaderLink(title: details.images[i].title, raw: details.images[i].source)
      }
    case .why:
      if let why = item.meta?.why, !why.isEmpty { LibraryReading(why) }
      ForEach(details.origins, id: \.self) { id in DiscoveryOrigin(id: id) }
    case .ask:
      ForEach(details.prompts, id: \.self) { prompt in
        Button { question = prompt; panel = nil } label: {
          HStack {
            Text(verbatim: prompt).multilineTextAlignment(.leading)
            Spacer()
            Image(systemName: "arrow.up.left")
          }.frame(minHeight: Measure.hit).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint("Opens an editable question")
      }
      Button("Ask your own question", systemImage: "bubble.left") {
        question = ""; panel = nil
      }.frame(minHeight: Measure.hit)
    }
  }
}
