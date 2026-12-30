import SwiftUI

struct AnswerStudies: View {
  struct Study: Decodable, Identifiable {
    let name, script: String
    let tags: [String]
    var id: String { name }
    static let all: [Self] = {
      guard let url = Bundle.main.url(forResource: "AnswerStudies", withExtension: "json"),
        let data = try? Data(contentsOf: url)
      else { return [] }
      return (try? JSONDecoder().decode([Study].self, from: data)) ?? []
    }()
  }
  @Environment(\.dismiss) private var dismiss
  @State private var selected = "Ridgeline"
  @State private var program = AnswerProgram()
  @State private var saved = [String: String]()
  @State private var catalog = false
  private var current: Study? { Study.all.first { $0.name == selected } }
  var body: some View {
    NavigationStack {
      VStack(spacing: Measure.inset) {
        ScrollViewReader { reader in
          ScrollView(.horizontal) {
            HStack(spacing: 20) {
              ForEach(Study.all) { example in
                Button {
                  selected = example.name
                } label: {
                  Text(example.name).font(TypeStyle.label)
                    .foregroundStyle(selected == example.name ? Ink.primary : Ink.secondary)
                    .frame(minHeight: Measure.hit)
                }.buttonStyle(.plain).accessibilityAddTraits(
                  selected == example.name ? .isSelected : []
                )
                .id(example.name)
              }
            }.padding(.horizontal, Measure.gutter)
          }.scrollIndicators(.hidden).onChange(of: selected) { _, name in
            reader.scrollTo(name, anchor: .center)
          }
        }
        ScrollView {
          VStack(alignment: .leading, spacing: 20) {
            if let problem = program.problem {
              Text(problem).foregroundStyle(Ink.warning)
            } else if let tree = program.tree {
              AnswerElement(node: tree, program: program)
              Divider()
              Text(current?.tags.joined(separator: " · ") ?? "").font(TypeStyle.caption)
                .foregroundStyle(Ink.secondary)
            } else if current == nil {
              Text("Couldn’t load the examples.").foregroundStyle(Ink.warning)
            } else {
              ProgressView()
            }
          }.padding(.horizontal, Measure.gutter).padding(.bottom, 40).frame(
            maxWidth: .infinity, alignment: .leading)
        }.id(selected)
      }.background(Ink.canvas).navigationTitle("Design Lab").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
          ToolbarItem(placement: .primaryAction) {
            Button("\(BokComponents.allowed.count) parts") { catalog = true }.accessibilityLabel(
              "Component index")
          }
        }.sheet(isPresented: $catalog) {
          NavigationStack {
            List {
              ForEach(BokComponents.groups.indices, id: \.self) { i in
                let group = BokComponents.groups[i]
                Section(group.0) {
                  ForEach(group.1, id: \.self) { tag in
                    let name = String(tag.prefix(while: { $0 != "(" }))
                    Button {
                      if let study = Study.all.first(where: { $0.tags.contains(name) }) {
                        selected = study.name
                        catalog = false
                      }
                    } label: {
                      VStack(alignment: .leading, spacing: 4) {
                        Text(name)
                        if tag != name {
                          Text(
                            String(tag.dropFirst(name.count + 1).dropLast()).replacingOccurrences(
                              of: ",", with: " · ")
                          ).font(.caption).foregroundStyle(Ink.secondary)
                        }
                      }
                    }
                  }
                }
              }
            }.navigationTitle("Components").navigationBarTitleDisplayMode(.inline)
              .toolbar { Button("Done") { catalog = false } }
          }
        }
        .sensoryFeedback(Feedback.selection, trigger: selected)
        .sensoryFeedback(Feedback.layer, trigger: catalog)
        .onChange(of: selected, initial: true) { _, name in
          program.onEdit = { saved[name] = $0 }
          if let current { program.load(current.script, state: saved[name] ?? "{}") }
        }.onDisappear {
          program.onEdit = nil
          program.stop()
        }
    }.preferredColorScheme(.dark).tint(Ink.primary)
  }
}
