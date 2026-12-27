import SwiftUI

struct Suggestion: Identifiable {
  let id, icon, title, detail, question: String
  static let ideas = [
    Suggestion(
      id: "ridge", icon: "🏔️", title: "Over the ridge", detail: "Trace a walk from valley to summit",
      question:
        "Chart a walk from the valley at 140 m to a ridge at 580 m, down to a pass at 410 m and up to the summit at 720 m."
    ),
    Suggestion(
      id: "tart", icon: "🍋", title: "A lemon tart",
      detail: "Put the ingredients on a shopping list",
      question: "Make a shopping list for a lemon tart."),
    Suggestion(
      id: "sound", icon: "🎬", title: "Hear it before you see it",
      detail: "Try two different cuts of the same scene",
      question:
        "Show me two cuts of a scene at a station. What changes if I hear the train before I see it?"
    ),
  ]
}

struct Welcome: View {
  let hero: Namespace.ID
  @Environment(Session.self) private var m
  @Environment(\.accessibilityReduceMotion) private var reduce
  private var writing: Bool { m.input.contains { !$0.isWhitespace } }
  private var showingTitle: Bool { m.staged?.question == m.input }
  private var open: Bool { m.showingSuggestions }
  private var feature: Item? { m.temporary ? nil : m.featured }
  private var lift: AnyTransition {
    reduce ? .opacity : .offset(y: 14).combined(with: .opacity)
  }

  var body: some View {
    GeometryReader { frame in
      let compact = frame.size.height < 370 || (m.attachment != nil && m.composerFocused)
      let headroom: CGFloat = compact ? 48 : 60
      ScrollView {
        VStack(spacing: 0) {
          Spacer(minLength: 12)
          if let staged = m.staged {
            VStack(spacing: 12) {
              artwork(staged)
              Text(staged.title).font(.title3.weight(.medium)).tracking(-0.5)
            }.multilineTextAlignment(.center)
              .opacity(showingTitle ? 1 : 0)
              .animation(Rhythm.change(reduce), value: showingTitle)
              .accessibilityElement(children: .combine).accessibilityHidden(!showingTitle)
              .transition(lift)
          } else if !writing || open {
            if !open {
              if m.temporary {
                VStack(spacing: 8) {
                  Text("Temporary chat").font(.title3.weight(.medium))
                  Text("This conversation won’t appear in history.").font(.subheadline)
                    .foregroundStyle(Ink.secondary)
                }.multilineTextAlignment(.center)
              } else {
                DailyPassage()
              }
            }
            VStack(spacing: 9) {
              if let item = feature {
                Button {
                  m.sheet = .finding
                } label: {
                  FindingPreview(item: item)
                }
                .matchedTransitionSource(id: Sheet.finding, in: hero)
                .accessibilityIdentifier("Featured discovery")
              }
              ForEach(
                open ? Suggestion.ideas : (feature == nil ? Array(Suggestion.ideas.prefix(1)) : [])
              ) { idea in
                suggestion(idea).transition(lift)
              }
            }
            .background {
              if !open {
                RoundedRectangle(cornerRadius: 23, style: .continuous)
                  .fill(Color(0x161616)).overlay(
                    RoundedRectangle(cornerRadius: 23).stroke(Ink.border, lineWidth: 0.6)
                  )
                  .padding(.horizontal, 9).offset(y: 8)
              }
            }
            .padding(.top, open ? 0 : (compact ? 12 : 25))
            .simultaneousGesture(
              DragGesture(minimumDistance: 22).onEnded { v in
                guard abs(v.translation.height) > abs(v.translation.width) * 1.6 else { return }
                if !open && v.translation.height < -32 { reveal(true) }
                if open && v.translation.height > 42 { reveal(false) }
              })
            disclosure.padding(.top, compact ? 4 : 8)
          } else if !m.composerFocused && m.draftFor == nil {
            disclosure
          }
          Spacer(minLength: 12)
        }
        .padding(.horizontal, 20)
        .frame(
          maxWidth: .infinity, minHeight: max(0, frame.size.height - headroom - (compact ? 18 : 0))
        )
        .background {
          Color.clear.contentShape(Rectangle()).onTapGesture { m.composerFocused = false }
        }
        .padding(.top, headroom)
      }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
    }
    .sensoryFeedback(.selection, trigger: open)
    .animation(Rhythm.change(reduce), value: writing)
    .animation(Rhythm.unfold(reduce), value: open)
    .animation(Rhythm.change(reduce), value: m.staged?.id)
    .animation(Rhythm.change(reduce), value: m.temporary)
    .animation(Rhythm.change(reduce), value: feature?.id)
    .onChange(of: m.input) { _, _ in
      if m.composerFocused && open { m.showingSuggestions = false }
    }
  }
  private func reveal(_ value: Bool) {
    if value { m.composerFocused = false }
    m.showingSuggestions = value
  }
  private var disclosure: some View {
    Button {
      reveal(!open)
    } label: {
      HStack(spacing: 7) {
        if writing && !open { Text("Suggestions").font(.subheadline) }
        Image(systemName: "chevron.down").glyph(13, weight: .semibold)
          .rotationEffect(.degrees(open ? 180 : 0))
      }.foregroundStyle(Ink.secondary).frame(minWidth: 60, minHeight: 44).contentShape(Rectangle())
    }.accessibilityLabel(open ? "Collapse" : "More suggestions")
  }
  private func artwork(_ idea: Suggestion) -> some View {
    Text(idea.icon).font(.system(size: 32)).saturation(0.57).frame(width: 44, height: 44)
      .accessibilityHidden(true)
  }
  private func suggestion(_ idea: Suggestion) -> some View {
    Button {
      m.stage(idea)
    } label: {
      PreviewRow(title: idea.title, detail: idea.detail) { artwork(idea) }
    }.accessibilityIdentifier("Suggestion " + idea.id).accessibilityHint(
      "Fills the message field for editing")
  }
}

private struct DailyPassage: View {
  @State private var showSource = false
  @Environment(\.accessibilityReduceMotion) private var reduce
  var body: some View {
    TimelineView(.everyMinute) { time in
      let passage = Daily.passage(time.date)
      Button {
        showSource.toggle()
      } label: {
        VStack(spacing: 12) {
          VStack(spacing: 4) {
            Text("“" + passage.opening)
            Text(passage.closing + "”").foregroundStyle(Color(0xd8d8dc))
          }.font(.title3).tracking(-0.55).lineSpacing(2)
          Text(showSource ? passage.book : passage.author)
            .font(.subheadline).foregroundStyle(Ink.secondary).contentTransition(.opacity)
        }.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      }.animation(Rhythm.change(reduce), value: showSource)
        .accessibilityIdentifier("Daily quote").accessibilityHint(
          showSource ? "Show author" : "Show source")
    }
  }
}
