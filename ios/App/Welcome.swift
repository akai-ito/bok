import SwiftUI

struct Welcome: View {
  @Environment(Session.self) private var m
  @Environment(\.reducedMotion) private var reduce
  private var writing: Bool { m.input.contains { !$0.isWhitespace } }
  var body: some View {
    GeometryReader { frame in
      let compact = frame.size.height < 370 || (m.attachment != nil && m.composerFocused)
      let headroom: CGFloat = compact ? 48 : 60
      ScrollView {
        VStack(spacing: 0) {
          Spacer(minLength: 12)
          if !writing {
            if m.temporary {
              VStack(spacing: 8) {
                Text("Temporary chat").font(TypeStyle.title)
                Text("This conversation won’t appear in history.").font(TypeStyle.detail)
                  .foregroundStyle(Ink.secondary)
              }.multilineTextAlignment(.center)
            } else {
              DailyPassage()
              if m.connection == nil && !m.composerFocused {
                Button("Set up Bok") { m.sheet = .settings }
                  .buttonStyle(.glass).padding(.top, Measure.gutter)
              }
            }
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
    .animation(Rhythm.change(reduce), value: writing)
    .animation(Rhythm.change(reduce), value: m.temporary)
  }
}

struct DailyPassage: View {
  @Environment(Session.self) private var session

  var body: some View {
    if let connection = session.connection {
      TimelineView(.everyMinute) { time in
        PersonalQuote(connection: connection, date: time.date)
      }
    } else {
      SamplePassage()
    }
  }
}

private struct SamplePassage: View {
  @State private var showSource = false
  @Environment(\.reducedMotion) private var reduce
  var body: some View {
    TimelineView(.everyMinute) { time in
      let passage = Daily.passage(time.date)
      Button {
        showSource.toggle()
      } label: {
        VStack(spacing: 12) {
          VStack(spacing: 4) {
            Text("“" + passage.opening)
            Text(passage.closing + "”").foregroundStyle(Ink.passage)
          }.font(.title3).tracking(-0.55).lineSpacing(2)
          Text(showSource ? passage.book : passage.author)
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary).contentTransition(.opacity)
        }.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      }.animation(Rhythm.change(reduce), value: showSource)
        .accessibilityIdentifier("Daily quote").accessibilityHint(
          showSource ? "Show author" : "Show source")
    }
  }
}
