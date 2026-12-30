import SwiftUI

func effortLabel(_ value: String) -> String {
  value == "xhigh" ? "Extra high" : value.capitalized
}

struct AnswerPicker: View {
  @Environment(Session.self) private var m
  @Environment(\.dismiss) private var dismiss
  @Environment(\.reducedMotion) private var reduce
  @State private var manual = AnswerMode.codex
  @State private var expanded = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Measure.content) {
          if m.hasStudio {
            Toggle(
              isOn: Binding(
                get: { m.mode == .auto },
                set: { automatic in
                  if automatic { manual = m.mode }
                  m.mode = automatic ? .auto : manual
                  expanded = false
                })
            ) {
              Label("Automatic", systemImage: "arrow.triangle.branch").font(TypeStyle.label)
            }.tint(Ink.success).frame(minHeight: Measure.hit)
            if m.mode == .auto {
              Text(
                "The Studio chooses between local answers and Codex for each question. Codex can search the web when needed."
              ).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            }
          }
          if !m.hasStudio && m.mode.needsStudio {
            Text("Mac Studio is unavailable. Choose Codex to continue.").font(TypeStyle.detail)
              .foregroundStyle(Ink.warning)
            provider(.codex, "cloud")
          } else if m.mode != .auto {
            HStack(spacing: Measure.gap) {
              provider(.codex, "cloud")
              if m.hasStudio { provider(.studio, "macstudio") }
            }
            if m.mode == .codex {
              if let catalog = m.catalogue {
                VStack(spacing: 0) {
                  Button {
                    expanded.toggle()
                  } label: {
                    HStack {
                      Text(m.selectedModel?.name ?? "Choose a model").font(TypeStyle.label)
                      Spacer()
                      Image(systemName: "chevron.down").glyph(13).rotationEffect(
                        .degrees(expanded ? 180 : 0))
                    }.frame(minHeight: 52).contentShape(Rectangle())
                  }.accessibilityIdentifier("Choose model")
                  if expanded {
                    modelRow(nil, "Use default")
                    ForEach(catalog.models) { option in modelRow(option.id, option.name) }
                  }
                }.padding(.horizontal, Measure.content).tile()
              } else if m.connection != nil {
                if let problem = m.catalogueProblem {
                  Button(problem + " Retry") { Task { await m.loadModels() } }
                } else {
                  WorkingLabel(title: "Loading models")
                }
              }
            } else if let studio = m.studioModel {
              Text(studio.name).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            } else if let problem = m.studioProblem {
              Button(problem + " Retry") { Task { await m.loadStudio() } }
            } else {
              WorkingLabel(title: "Checking the Studio")
            }
            if let choice = m.selectedModel, !choice.efforts.isEmpty {
              ReasoningSlider(
                labels: choice.efforts.map(effortLabel),
                selection: Binding(
                  get: {
                    choice.efforts.firstIndex(of: m.pickedEffort ?? choice.standard) ?? 0
                  },
                  set: { i in
                    guard choice.efforts.indices.contains(i) else { return }
                    let level = choice.efforts[i]
                    m.pickedEffort = level == choice.standard ? nil : level
                  }))
            }
            Text(
              m.mode == .studio
                ? (m.temporary || m.draftFor != nil
                  ? "This turn stays on the Studio without web search."
                  : "Studio can send search terms from your question or an attached Discovery to Codex for web lookup.")
                : m.draftFor != nil
                  ? "Drafts use the selected email without web search."
                  : "Codex searches the web when useful."
            ).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            if m.pickedEffort != nil || m.pickedModel != nil {
              Button("Reset model and effort") {
                m.pickedModel = nil
                m.pickedEffort = nil
              }
              .font(TypeStyle.filter).frame(minHeight: Measure.hit)
            }
          }
        }.buttonStyle(.plain).padding(Measure.gutter)
          .animation(Rhythm.change(reduce), value: m.mode)
          .animation(Rhythm.change(reduce), value: expanded)
          .sensoryFeedback(Feedback.selection, trigger: m.mode)
          .sensoryFeedback(Feedback.selection, trigger: m.pickedModel)
      }.background(Ink.canvas).navigationTitle("Answer settings").navigationBarTitleDisplayMode(
        .inline
      )
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }.accessibilityIdentifier("Finish model choice")
        }
      }
    }.task(id: "\(m.mode.rawValue)-\(m.hasStudio)") {
      if m.mode == .studio { await m.loadStudio() }
      if m.mode == .codex && m.catalogue == nil { await m.loadModels() }
    }
  }
  private func provider(_ mode: AnswerMode, _ symbol: String) -> some View {
    Button {
      m.mode = mode
      expanded = false
    } label: {
      Label(mode.name, systemImage: symbol).font(TypeStyle.filter)
        .frame(maxWidth: .infinity, minHeight: 50)
        .background(
          m.mode == mode ? Ink.selectedTab : Ink.quietControl, in: .rect(cornerRadius: 16))
    }.accessibilityAddTraits(m.mode == mode ? .isSelected : [])
  }
  private func modelRow(_ id: String?, _ title: String) -> some View {
    Button {
      m.pickedModel = id
      expanded = false
    } label: {
      HStack {
        Text(title).font(TypeStyle.body)
        Spacer()
        if m.pickedModel == id { Image(systemName: "checkmark").glyph(14) }
      }.frame(minHeight: Measure.hit).contentShape(Rectangle())
    }.accessibilityAddTraits(m.pickedModel == id ? .isSelected : [])
  }
}
