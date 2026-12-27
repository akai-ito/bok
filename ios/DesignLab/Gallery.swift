import ParallaxLogic
import SwiftUI

@main struct DesignLab: App {
  var body: some Scene {
    WindowGroup {
      Specimens().preferredColorScheme(.dark).tint(Ink.primary)
    }
  }
}

private struct Specimens: View {
  @State private var page = 0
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
      }.padding(.horizontal, Measure.gutter)
      Picker("Section", selection: $page) {
        Text("Components").tag(0)
        Text("Palette").tag(1)
        Text("Motion").tag(2)
      }.pickerStyle(.segmented).padding(.horizontal, Measure.gutter)
      ScrollView {
        Group {
          switch page {
          case 0: Components()
          case 1: Palette()
          default: Motion()
          }
        }.padding(.horizontal, Measure.gutter).padding(.top, 10).padding(.bottom, 36)
          .dynamicTypeSize(bigger ? .accessibility2 : type)
          .environment(\.previewReducedMotion, reduced || reduceMotion)
          .environment(\.previewSolid, solid || reduceTransparency)
      }.id(page)
    }.padding(.top, 4).background(Ink.canvas.ignoresSafeArea())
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
        ScrollView(.horizontal) {
          HStack(spacing: 8) {
            ForEach(["All", "Chats", "Saved", "Mail", "Plans"], id: \.self) { value in
              Button {
                selected = value
              } label: {
                ScopeLabel(title: value, selected: value == selected)
              }
              .accessibilityAddTraits(selected == value ? .isSelected : [])
            }
          }
        }.scrollIndicators(.hidden).sensoryFeedback(Feedback.selection, trigger: selected)
      }
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          GroupLabel("Interactive list")
          Spacer()
          Button(receiving ? "Finish list" : "Replay stream") {
            if !receiving { checked.removeAll() }
            receiving.toggle()
          }.font(TypeStyle.detail).frame(minHeight: Measure.hit)
        }
        if let sample {
          CheckableAnswer(panel: sample, streaming: receiving, checked: $checked)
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
    }.frame(maxWidth: .infinity, alignment: .leading).buttonStyle(.plain)
  }
}

private struct Palette: View {
  let roles: [(String, Color)] = [
    ("Canvas", Ink.canvas), ("Card", Ink.surface), ("Message", Ink.message), ("Raised", Ink.raised),
  ]
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      GroupLabel("Surfaces and text")
      VStack(spacing: 8) {
        ForEach(roles, id: \.0) { name, color in
          HStack {
            Text(name).font(TypeStyle.label).foregroundStyle(Ink.primary)
            Spacer()
            Text("Secondary").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          }.padding(16).background(color, in: .rect(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Ink.border))
        }
      }
      GroupLabel("Status")
      VStack(alignment: .leading, spacing: 15) {
        Label("Saved", systemImage: "checkmark.circle").foregroundStyle(Ink.success)
        Label("Connection interrupted", systemImage: "exclamationmark.triangle").foregroundStyle(
          Ink.warning)
        Label("Remove draft", systemImage: "trash").foregroundStyle(Ink.danger)
      }.frame(maxWidth: .infinity, alignment: .leading).padding(18).tile()
      GroupLabel("Type")
      VStack(alignment: .leading, spacing: 10) {
        Text("Page title").font(TypeStyle.title)
        Text("Section heading").font(TypeStyle.headline)
        Text("The last light over the harbour.").font(TypeStyle.body)
        Text("A quieter second line.").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        Text("12 January").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      }
    }
  }
}

private struct Motion: View {
  @Environment(\.reducedMotion) var reduce
  @State private var open = false
  @State private var menu = false
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      GroupLabel("Expand in place")
      Button {
        open.toggle()
      } label: {
        VStack(spacing: 9) {
          PreviewRow(title: "A walk along the ridge", detail: "Trace the climb to the summit") {
            Text("🏔️").font(.largeTitle).saturation(0.57)
          }
          if open {
            PreviewRow(title: "A lemon tart", detail: "Make a shopping list") {
              Text("🍋").font(.largeTitle).saturation(0.57)
            }
            .transition(Rhythm.lift(reduce))
          }
          Image(systemName: "chevron.down").glyph(13).rotationEffect(.degrees(open ? 180 : 0))
            .frame(width: 44, height: 44)
        }
      }.accessibilityLabel(open ? "Collapse" : "Expand")
        .animation(Rhythm.unfold(reduce), value: open).sensoryFeedback(
          Feedback.selection, trigger: open)
      GroupLabel("Open a layer")
      Button {
        menu.toggle()
      } label: {
        ZStack(alignment: .leading) {
          VStack(alignment: .leading, spacing: 8) {
            Label("Show menu", systemImage: "line.3.horizontal").font(TypeStyle.label)
            Text("The controls below stay in place.").font(TypeStyle.detail).foregroundStyle(
              Ink.secondary)
          }.padding(18).blur(radius: menu && !reduce ? 10 : 0)
          if menu {
            VStack(alignment: .leading, spacing: 16) {
              Label("Home", systemImage: "house")
              Label("Plans", systemImage: "calendar")
            }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
              .background(Ink.drawer.opacity(0.94)).transition(Rhythm.slide(reduce))
          }
        }.frame(maxWidth: .infinity, minHeight: 112, alignment: .leading).tile().clipShape(
          .rect(cornerRadius: Measure.cardRadius))
      }.accessibilityLabel("Toggle menu").accessibilityAddTraits(menu ? .isSelected : []).animation(
        Rhythm.layer(reduce), value: menu)
      GroupLabel("Feedback")
      WorkingLabel(title: "Reading the article")
    }.buttonStyle(.plain)
  }
}
