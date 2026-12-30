import ParallaxLogic
import SwiftUI

struct Specimens: View {
  var embedded = false
  @Environment(\.dismiss) private var dismiss
  @State private var page = 0
  @State private var studies = false
  @State private var bigger = false
  @State private var reduced = false
  @State private var solid = false
  @Environment(\.reducedMotion) private var reduceMotion
  @Environment(\.solidControls) private var reduceTransparency
  @Environment(\.dynamicTypeSize) private var type
  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Text("Design Lab").font(.title2.weight(.semibold)).tracking(-0.55)
        Spacer()
        Menu {
          Toggle("Large text", isOn: $bigger)
          Toggle("Reduce motion", isOn: $reduced)
          Toggle("Solid surfaces", isOn: $solid)
        } label: {
          Image(systemName: "slider.horizontal.3").glyph().roundGlass()
        }.accessibilityLabel("Appearance")
        if embedded {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark").glyph().roundGlass()
          }
          .accessibilityLabel("Close Design Lab")
        }
      }.padding(.horizontal, Measure.gutter)
      if page == 0 {
        Button {
          studies = true
        } label: {
          HStack {
            Label("Interactive answers", systemImage: "slider.horizontal.below.sun.max")
            Spacer()
            Text(String(BokComponents.allowed.count)).foregroundStyle(Ink.secondary)
            Image(systemName: "chevron.right").font(.footnote)
          }.font(TypeStyle.label).frame(minHeight: Measure.hit).contentShape(Rectangle())
        }.padding(.horizontal, Measure.gutter).sheet(isPresented: $studies) {
          AnswerStudies().dynamicTypeSize(bigger ? .accessibility2 : type)
            .environment(\.previewReducedMotion, reduced || reduceMotion)
            .environment(\.previewSolid, solid || reduceTransparency)
        }
      }
      Picker("Section", selection: $page) {
        Text("Components").tag(0)
        Text("Palette").tag(1)
        Text("Motion").tag(2)
        Text("Health").tag(3)
      }.pickerStyle(.segmented).padding(.horizontal, Measure.gutter)
      ScrollView {
        Group {
          switch page {
          case 0: Components()
          case 1: Palette()
          case 3: HealthSpecimen()
          default: Motion()
          }
        }.padding(.horizontal, Measure.gutter).padding(.top, 10).padding(.bottom, 36)
          .dynamicTypeSize(bigger ? .accessibility2 : type)
          .environment(\.previewReducedMotion, reduced || reduceMotion)
          .environment(\.previewSolid, solid || reduceTransparency)
      }.id(page).transition(.opacity)
    }.animation(Rhythm.change(reduced || reduceMotion), value: page).padding(.top, 4).background(
      Ink.canvas.ignoresSafeArea())
  }
}

private struct GroupLabel: View {
  let text: String
  init(_ text: String) { self.text = text }
  var body: some View {
    Text(text).font(TypeStyle.detail.weight(.medium)).foregroundStyle(Ink.secondary)
      .accessibilityAddTraits(.isHeader)
  }
}

private struct Components: View {
  @State private var selected = "All"
  @State private var checked: Set<Int> = [1]
  @State private var receiving = false
  @State private var replay = 0
  // Pause on a real partial payload so a check can be made before the next update.
  private var sample: Panel? {
    let rows = [
      #"{"label":"Unwaxed lemons","quantity":"4"}"#,
      #"{"label":"Butter","quantity":"150 g"}"#,
      #"{"label":"Caster sugar","quantity":"90 g"}"#,
    ].prefix(receiving ? 2 : 3).joined(separator: ",")
    let json = #"{"kind":"list","title":"Lemon tart","items":[\#(rows)]}"#
    return try? JSONDecoder().decode(Panel.self, from: Data(json.utf8))
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 24) {
      VStack(alignment: .leading, spacing: 10) {
        GroupLabel("Suggestion")
        PreviewRow(title: "Hear it before you see it", detail: "Try two cuts of the same scene") {
          Text("🎬").font(.largeTitle).saturation(0.57)
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        GroupLabel("Search filters")
        ScopeStrip(
          values: ["All", "Chats", "Saved", "Mail", "Plans", "Strength training"].map { ($0, $0) },
          selection: $selected)
      }
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          GroupLabel("Interactive list")
          Spacer()
          Button(receiving ? "Finish list" : "Replay stream") {
            if !receiving {
              checked.removeAll()
              replay += 1
            }
            receiving.toggle()
          }.font(TypeStyle.detail).frame(minHeight: Measure.hit)
        }
        if let sample {
          CheckableAnswer(panel: sample, streaming: receiving, checked: $checked).id(replay)
        } else {
          Text("Invalid list example").foregroundStyle(Ink.danger)
        }
      }
      VStack(alignment: .leading, spacing: 12) {
        GroupLabel("Glass and glyphs")
        HStack(spacing: 16) {
          HomeGlyph().stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
            .frame(width: 21, height: 21).roundGlass()
          ForEach(["calendar", "heart", "circle.grid.2x2", "magnifyingglass"], id: \.self) {
            Image(systemName: $0).glyph(Measure.glyph).roundGlass()
          }
        }
        WorkingLabel(title: "Checking sources")
      }
      LibrarySpecimen()
    }.frame(maxWidth: .infinity, alignment: .leading).buttonStyle(.plain)
  }
}

private struct Palette: View {
  private let surfaces: [(String, InkRole)] = [
    ("Canvas", .canvas), ("Reading", .reading), ("Card", .card), ("Message", .message),
    ("Raised", .raised), ("Drawer", .drawer),
  ]
  private let accents: [(String, InkRole)] = [
    ("Water", .water), ("Violet", .violet), ("Sage", .sage), ("Rose", .rose),
    ("Amber", .amber), ("Gold", .figureHighlight),
  ]
  @State private var surface = InkRole.reading

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gutter) {
      GroupLabel("Surfaces and text")
      VStack(alignment: .leading, spacing: Measure.inset) {
        ReadingHeading("The harbour at dusk", eyebrow: "Field notebook", detail: "Reading title")
        Text("The last ferry turns west as the harbour lights come on.")
          .font(TypeStyle.body).foregroundStyle(Ink.passage).lineSpacing(4)
        Text("A quieter second line").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        Label("Source", systemImage: "arrow.up.right")
          .font(TypeStyle.filter).foregroundStyle(Ink.Data.water)
      }
      .padding(Measure.content).background(surface.color, in: .rect(cornerRadius: Measure.cardRadius))
      .overlay(RoundedRectangle(cornerRadius: Measure.cardRadius).strokeBorder(Ink.border))
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 136))], spacing: Measure.gap) {
        ForEach(surfaces, id: \.1) { name, role in
          Button { surface = role } label: {
            swatch(name, role)
              .overlay(alignment: .topTrailing) {
                if role == surface {
                  Image(systemName: "checkmark").font(.footnote).foregroundStyle(Ink.Data.water)
                }
              }
          }.buttonStyle(.plain).accessibilityHint("Applies this colour to the reading sample")
            .accessibilityAddTraits(role == surface ? .isSelected : [])
        }
      }
      GroupLabel("Highlights")
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 136))], spacing: Measure.gap) {
        ForEach(accents, id: \.1) { name, role in swatch(name, role) }
      }
      GroupLabel("Status")
      VStack(alignment: .leading, spacing: Measure.content) {
        Label("Saved", systemImage: "checkmark.circle").foregroundStyle(Ink.success)
        Label("Connection interrupted", systemImage: "exclamationmark.triangle").foregroundStyle(
          Ink.warning)
        Label("Remove draft", systemImage: "trash").foregroundStyle(Ink.danger)
      }.frame(maxWidth: .infinity, alignment: .leading).padding(Measure.content).tile()
      GroupLabel("Typography")
      VStack(alignment: .leading, spacing: Measure.inset) {
        Text("Reading title").font(TypeStyle.readingTitle)
        Text("Page title").font(TypeStyle.title)
        Text("Article preview").font(TypeStyle.readingRow)
        Text("Section heading").font(TypeStyle.headline)
        Text("Body text").font(TypeStyle.body)
        Text("Secondary detail").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        Text("Time and source").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
        Text("12,480").font(TypeStyle.value)
      }
    }
  }

  private func swatch(_ name: String, _ role: InkRole) -> some View {
    HStack(spacing: Measure.gap) {
      Circle().fill(role.color).overlay(Circle().strokeBorder(Ink.border))
        .frame(width: 30, height: 30)
      VStack(alignment: .leading, spacing: Measure.tight) {
        Text(verbatim: name).font(TypeStyle.filter).foregroundStyle(Ink.primary)
        Text(verbatim: String(format: "#%06X", role.rawValue)).font(TypeStyle.caption.monospaced())
          .foregroundStyle(Ink.secondary)
      }
    }
    .frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
    .multilineTextAlignment(.leading).contentShape(Rectangle()).accessibilityElement(children: .combine)
  }
}

private struct ReadingExample: View {
  @State private var loading = true
  @Environment(\.reducedMotion) private var reduce

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.inset) {
      Text("Loading and reading").font(TypeStyle.title).accessibilityAddTraits(.isHeader)
      Toggle("Load sample rows", isOn: $loading)
      VStack(alignment: .leading, spacing: Measure.gap) {
        if loading {
          LoadingRows("Opening notebook", count: 2)
        } else {
          ReadingRow(title: "Last light", preview: "The best time to see the harbour is after sunset.",
                     detail: "Notebook")
          ReadingRow(title: "Travelling with a folding bicycle on the local ferry",
                     preview: "Where to board and what to bring.", detail: "Saved")
        }
      }
      .padding(Measure.content).readingPage().clipShape(.rect(cornerRadius: Measure.cardRadius))
      .animation(Rhythm.change(reduce), value: loading)
      GroupLabel("Mail activity")
      MailReviewRow(title: "Friday ferry timetable", source: "Mail", queued: Date.now,
                    status: loading ? "working" : "complete",
                    actions: loading ? [] : ["Moved to Travel"])
    }
  }
}

private struct CallExample: View {
  @State private var began: Date? = Date.now.addingTimeInterval(-162)
  @State private var muted = false
  @State private var away = true
  @State private var speaker = false

  var body: some View {
    HStack {
      Spacer(minLength: 0)
      if let began {
        CallControls(
          status: muted ? "Muted" : "Listening", connectedAt: began, muted: muted,
          canMute: true, speaker: speaker, output: speaker ? "Speaker" : "iPhone",
          externalOutput: false, audioPaused: false, mute: { muted.toggle() },
          returnToCall: away ? { away = false } : nil, route: { speaker.toggle() },
          end: { self.began = nil })
      } else {
        StartCallButton {
          muted = false
          speaker = false
          away = true
          began = .now
        }
      }
      Spacer(minLength: 0)
    }
  }
}

private struct Motion: View {
  @Environment(\.reducedMotion) var reduce
  @State private var open = false
  @State private var menu = false

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      EffortPreview()
      GroupLabel("Live call")
      CallExample()
      GroupLabel("Dictation")
      VStack(alignment: .leading, spacing: Measure.inset) {
        Label("Listening on Studio", systemImage: "mic.fill").font(TypeStyle.detail).foregroundStyle(VoiceStyle.sky)
        VoiceWords(text: "What makes a sentence succinct?")
        VoiceBars(levels: Array(repeating: [Float](arrayLiteral: 0, 0.02, 0.09, 0.31, 0.64, 0.77, 0.32, 0.15, 0, 0.16, 0.95, 0.61, 0.24, 0.08, 0, 0, 0), count: 8).flatMap { $0 })
      }.voicePanel()
      GroupLabel("Expand in place")
      VStack(spacing: 8) {
        Button {
          withAnimation(Rhythm.unfold(reduce)) { open.toggle() }
        } label: {
          PreviewRow(title: "A walk along the ridge", detail: "Trace the climb to the summit") {
            Text("🏔️").font(.largeTitle).saturation(0.57)
          }
        }.accessibilityLabel(open ? "Collapse" : "Expand")
        if open {
          PreviewRow(title: "A lemon tart", detail: "Make a shopping list") {
            Text("🍋").font(.largeTitle).saturation(0.57)
          }.transition(Rhythm.lift(reduce))
        }
        Button {
          withAnimation(Rhythm.unfold(reduce)) { open.toggle() }
        } label: {
          Image(systemName: "chevron.down").glyph(13)
            .rotationEffect(.degrees(open ? 180 : 0)).transaction {
              if reduce { $0.animation = nil }
            }
            .frame(maxWidth: .infinity, minHeight: Measure.hit).contentShape(Rectangle())
        }.accessibilityLabel("Toggle suggestions")
      }.sensoryFeedback(Feedback.layer, trigger: open)
      GroupLabel("Open a layer")
      Button {
        withAnimation(Rhythm.layer(reduce)) { menu.toggle() }
      } label: {
        ZStack(alignment: .leading) {
          VStack(alignment: .leading, spacing: 8) {
            Label("Show menu", systemImage: "line.3.horizontal").font(TypeStyle.label)
            Text("The controls below stay in place.").font(TypeStyle.detail).foregroundStyle(
              Ink.secondary)
          }.padding(18).blur(radius: menu && !reduce ? 10 : 0).opacity(menu ? 0 : 1)
          VStack(alignment: .leading, spacing: 14) {
            Label("Home", systemImage: "house")
            Label("Plans", systemImage: "calendar")
          }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Ink.drawer)
            .offset(x: menu || reduce ? 0 : -76).opacity(menu ? 1 : 0)
        }.frame(maxWidth: .infinity, minHeight: 112, alignment: .leading).tile()
          .clipShape(.rect(cornerRadius: Measure.cardRadius))
      }.accessibilityLabel("Toggle menu").accessibilityValue(menu ? "Open" : "Closed")
        .accessibilityAddTraits(menu ? .isSelected : [])
        .sensoryFeedback(Feedback.layer, trigger: menu)
      ReadingExample()
      GroupLabel("Feedback")
      Text("Compare the taps used across the app.").font(TypeStyle.detail).foregroundStyle(
        Ink.secondary)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 132))], spacing: Measure.gap) {
        FeedbackSample(title: "Check", glyph: "checkmark.circle.fill", effect: Feedback.check)
        FeedbackSample(title: "Uncheck", glyph: "circle", effect: Feedback.release)
        FeedbackSample(title: "Selection", glyph: "checkmark.circle", effect: Feedback.selection)
        FeedbackSample(title: "Send", glyph: "arrow.up.circle", effect: Feedback.send)
        FeedbackSample(title: "Log set", glyph: "dumbbell", effect: Feedback.record)
        FeedbackSample(title: "Success", glyph: "checkmark.seal", effect: Feedback.confirm)
      }
    }.buttonStyle(.plain)
  }
}

private struct FeedbackSample: View {
  let title, glyph: String
  let effect: SensoryFeedback
  @State private var taps = 0
  var body: some View {
    Button {
      taps += 1
    } label: {
      Label(title, systemImage: glyph).font(TypeStyle.label)
        .frame(maxWidth: .infinity, minHeight: Measure.hit).contentShape(Rectangle())
    }.buttonStyle(.glass).sensoryFeedback(effect, trigger: taps)
  }
}

/// Local tactile study. Moving the dial never changes a model request.
private struct EffortPreview: View {
  private static let labels = ["Low", "Medium", "High", "Extra high"]
  @State private var level = 1
  @GestureState private var horizontal: Bool?
  @Environment(\.reducedMotion) private var reduce
  private var last: Int { Self.labels.count - 1 }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Response effort").font(TypeStyle.label)
        Spacer()
        Text(Self.labels[level]).font(TypeStyle.detail).foregroundStyle(Ink.primary)
          .contentTransition(.opacity)
      }
      GeometryReader { frame in
        let step = max(1, (frame.size.width - 24) / CGFloat(last))
        ZStack(alignment: .leading) {
          ForEach(0...(last * 6), id: \.self) { i in
            Capsule().fill(
              i == level * 6 ? Ink.primary : i % 6 == 0 ? Ink.secondary : Ink.outline.opacity(0.55)
            )
            .frame(width: i % 6 == 0 ? 3 : 1.5, height: i % 6 == 0 ? 23 : 9)
            .position(x: 12 + CGFloat(i) * step / 6, y: 24)
          }
          Capsule().fill(Ink.primary).frame(width: 8, height: 32)
            .position(x: 12 + CGFloat(level) * step, y: 24)
        }.frame(width: frame.size.width, height: 48).contentShape(Rectangle())
          .onTapGesture { position in select(position.x, step: step) }
          .simultaneousGesture(
            DragGesture(minimumDistance: 5)
              .updating($horizontal) { sample, locked, _ in
                if locked == nil {
                  locked = abs(sample.translation.width) > abs(sample.translation.height)
                }
              }
              .onChanged { sample in
                if horizontal == true { select(sample.location.x, step: step) }
              })
      }.frame(height: 48)
      Text("Drag across the marks to try each level.").font(TypeStyle.caption).foregroundStyle(
        Ink.secondary)
    }.padding(Measure.content).tile()
      .animation(Rhythm.tap(reduce), value: level)
      .sensoryFeedback(Feedback.selection, trigger: level)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Response effort preview")
      .accessibilityValue(Self.labels[level])
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: level = min(last, level + 1)
        case .decrement: level = max(0, level - 1)
        @unknown default: break
        }
      }
  }
  private func select(_ x: CGFloat, step: CGFloat) {
    let index = max(0, min(last, Int(((x - 12) / step).rounded())))
    if level != index { level = index }
  }
}
