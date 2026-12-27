import SwiftUI

enum LibrarySection: String, CaseIterable {
  case saved = "Saved"
  case discoveries = "Discoveries"
}

struct LibrarySpecimen: View {
  @State private var section = LibrarySection.saved
  @State private var longWord = false
  @State private var drafts = 1
  @State private var action = ""

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.inset) {
      Text("Library").font(TypeStyle.title).accessibilityAddTraits(.isHeader)
      LibraryPicker(selection: $section)
      if section == .saved {
        BookmarkLabel(title: "The blue hour", source: "From Discoveries", discovery: true)
        Divider()
        BookmarkLabel(
          title: "How to make a cyanotype on a cloudy afternoon",
          source: "From a chat", discovery: false)
      }
      LibraryShortcuts(
        word: longWord ? "incommensurable" : "liminal", draftCount: drafts,
        practice: { action = "Word practice" }, next: { longWord.toggle() },
        mail: { action = "Mail" }, drafts: { action = "Drafts" },
        messages: { action = "Messages" })
      Stepper("Draft count · \(drafts)", value: $drafts, in: 0...100)
      if !action.isEmpty { Text(action).font(TypeStyle.detail) }
    }
  }
}

struct LibraryPicker: View {
  @Binding var selection: LibrarySection
  @Environment(\.reducedMotion) private var reduce
  @Environment(\.dynamicTypeSize) private var size
  @Namespace private var highlight

  var body: some View {
    let layout =
      size.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    layout {
      ForEach(LibrarySection.allCases, id: \.self) { section in
        Button {
          withAnimation(Rhythm.tap(reduce)) { selection = section }
        } label: {
          Text(section.rawValue).font(TypeStyle.filter).padding(.vertical, Measure.gap)
            .frame(maxWidth: .infinity, minHeight: Measure.hit)
            .background {
              if selection == section {
                Capsule().fill(Ink.selectedTab).matchedGeometryEffect(id: "section", in: highlight)
              }
            }.contentShape(Rectangle())
        }.accessibilityAddTraits(selection == section ? .isSelected : [])
      }
    }.buttonStyle(.plain).padding(3).background(Ink.surface, in: .rect(cornerRadius: 25))
      .sensoryFeedback(Feedback.selection, trigger: selection)
  }
}

struct BookmarkLabel: View {
  let title: String
  let source: String
  let discovery: Bool

  var body: some View {
    HStack(spacing: Measure.inset) {
      if discovery {
        Image(systemName: "circle.lefthalf.filled").glyph(23).foregroundStyle(Ink.Figure.blue)
          .frame(width: Measure.artSize, height: Measure.artSize)
          .background(Ink.Figure.blue.opacity(0.16), in: .rect(cornerRadius: Measure.artRadius))
          .accessibilityHidden(true)
      } else {
        Image(systemName: "bookmark").glyph().accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: Measure.tight) {
        Text(title).font(TypeStyle.cardTitle).lineLimit(2)
        Text(source).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      }.frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: "chevron.right").glyph(12).foregroundStyle(Ink.control)
        .accessibilityHidden(true)
    }.multilineTextAlignment(.leading).padding(.vertical, Measure.gap)
      .frame(minHeight: Measure.hit).contentShape(Rectangle())
      .accessibilityElement(children: .combine)
  }
}

struct LibraryShortcuts: View {
  let word: String?
  let draftCount: Int
  let practice: () -> Void
  let next: (() -> Void)?
  let mail: () -> Void
  let drafts: () -> Void
  let messages: () -> Void
  @Environment(\.dynamicTypeSize) private var size
  @Environment(\.reducedMotion) private var reduce

  var body: some View {
    VStack(spacing: Measure.content) {
      HStack(spacing: Measure.inset) {
        Button(action: practice) {
          ViewThatFits(in: .horizontal) {
            HStack {
              currentWord.fixedSize()
              Spacer(minLength: Measure.inset)
              caption.fixedSize()
            }
            VStack(alignment: .leading, spacing: Measure.tight) {
              currentWord
              caption
            }
          }.frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
            .multilineTextAlignment(.leading).contentShape(Rectangle())
        }.accessibilityLabel("Word practice").accessibilityValue(word ?? "Add a word")
        if let next {
          Button(action: next) {
            Image(systemName: "arrow.right").glyph().roundGlass()
          }.accessibilityLabel("Next word")
        }
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Measure.inset) {
          mailbox.tile()
          inbox.tile()
        }
        VStack(spacing: Measure.inset) {
          mailbox.tile()
          inbox.tile()
        }
      }
    }.buttonStyle(.plain)
  }

  private var currentWord: some View {
    Text(word ?? "Add a word").font(.system(.title, design: .serif))
      .contentTransition(reduce ? .identity : .opacity)
  }

  private var caption: some View {
    Text("Word practice").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
  }

  private var mailbox: some View {
    let layout =
      size.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    return layout {
      Button(action: mail) {
        Label("Mail", systemImage: "envelope").font(TypeStyle.cardTitle)
          .padding(.horizontal, Measure.gap)
          .frame(maxWidth: .infinity, minHeight: 66).contentShape(Rectangle())
      }
      if draftCount > 0 {
        Button(action: drafts) {
          Text(draftCount == 1 ? "1 draft" : "\(draftCount) drafts")
            .font(TypeStyle.caption.weight(.medium)).foregroundStyle(Ink.review)
            .padding(.horizontal, Measure.gap)
            .frame(minWidth: Measure.hit, minHeight: 66).contentShape(Rectangle())
        }.accessibilityHint("Review drafts")
      }
    }
  }

  private var inbox: some View {
    Button(action: messages) {
      Label("Messages", systemImage: "bubble.left.and.bubble.right")
        .font(TypeStyle.cardTitle).padding(.horizontal, Measure.inset)
        .frame(maxWidth: .infinity, minHeight: 66).contentShape(Rectangle())
    }
  }
}
