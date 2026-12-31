import ParallaxLogic
import SwiftUI

private func providerName(_ id: String?) -> String {
  if id == "decider" { return "Studio decider" }
  return AnswerMode(rawValue: id ?? "")?.name ?? id ?? "Unavailable"
}

private extension ModelTask {
  var group: String {
    switch task {
    case "chat", "draft", "chat_title", "live_voice", "interactive_answer", "daily_quote":
      "Everyday"
    case "mail_review", "message_review", "learning", "message_learning": "Background"
    case "discovery", "discovery_media", "discovery_selection", "editorial": "Discoveries"
    default: "Other tasks"
    }
  }

  func summary(_ catalogue: ModelCatalogue) -> String {
    let provider = providerName(effective.provider)
    if effective.provider == "codex", let id = effective.model {
      return provider + " · " + (catalogue.lookup(id)?.name ?? id)
    }
    return provider
  }
}

struct ModelDefaults: View {
  @Environment(Session.self) private var session

  var body: some View {
    List {
      if let catalogue = session.catalogue {
        ForEach(["Everyday", "Background", "Discoveries", "Other tasks"], id: \.self) { group in
          let tasks = catalogue.tasks.filter { $0.group == group }
          if !tasks.isEmpty {
            Section(group) {
              ForEach(tasks) { task in
                NavigationLink {
                  ModelTaskSettings(taskID: task.id)
                } label: {
                  VStack(alignment: .leading, spacing: 4) {
                    Text(task.title)
                    Text(task.summary(catalogue))
                      .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
                  }
                  .padding(.vertical, 2)
                  .badge(task.overrides.customized ? Text("Custom") : nil)
                }
              }
            }
          }
        }
      } else if let issue = session.catalogueProblem {
        Text(issue).foregroundStyle(Ink.warning)
        Button("Try again") { Task { await session.loadModels() } }
      } else {
        WorkingLabel(title: "Loading models")
      }
    }
    .navigationTitle("Model defaults")
    .scrollContentBackground(.hidden).background(Ink.canvas)
    .task { await session.loadModels() }
    .refreshable { await session.loadModels() }
  }
}

private struct ModelTaskSettings: View {
  let taskID: String
  @Environment(Session.self) private var session
  @State private var issue: String?
  @State private var confirmingReset = false
  @State private var grantingShell = false
  @State private var pendingShell: Bool?
  @State private var editingTimeout = false
  @State private var seconds = ""

  private var task: ModelTask? { session.catalogue?.task(taskID) }

  var body: some View {
    Form {
      if let task, let catalogue = session.catalogue {
        Section {
          Text(task.description)
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          if task.fields.contains("provider") {
            Picker("Provider", selection: selection(task.overrides.provider, ModelChange.provider)) {
              Text("Default · " + providerName(task.defaults.provider)).tag(nil as String?)
              ForEach(task.providers, id: \.self) { id in
                Text(providerName(id)).tag(Optional(id))
              }
            }
            .accessibilityIdentifier("Task provider")
          } else {
            LabeledContent("Provider", value: providerName(task.effective.provider))
          }
          model(task, catalogue)
          if task.fields.contains("reasoning") { reasoning(task, catalogue) }
        } footer: {
          if task.fields.contains("provider") {
            if task.id != "chat" && task.fields.contains("web_search") {
              Text("Changing provider resets the model, reasoning and web search for this task.")
            } else {
              Text("Changing provider resets the model and reasoning for this task.")
            }
          }
        }

        Section {
          if task.fields.contains("web_search") {
            setting("Web search", task.overrides.webSearch, task.defaults.webSearch, ModelChange.webSearch)
          }
          if task.fields.contains("shell") {
            if task.sources["shell"] == "Access disabled" {
              LabeledContent("Server shell", value: "Access disabled")
            } else {
              setting("Server shell", task.overrides.shell, task.defaults.shell, ModelChange.shell)
            }
          }
          if task.fields.contains("timeout_seconds"), let limit = task.effective.timeoutSeconds {
            Button {
              seconds = String(limit)
              editingTimeout = true
            } label: {
              LabeledContent("Time limit") {
                let unit = limit.isMultiple(of: 60) ? "\(limit / 60) min" : "\(limit) s"
                HStack {
                  Text((task.overrides.timeoutSeconds == nil ? "Default · " : "") + unit)
                  Image(systemName: "pencil").accessibilityHidden(true)
                }
              }
            }
            .accessibilityIdentifier("Task timeout")
            .alert("Time limit", isPresented: $editingTimeout) {
              TextField("Seconds", text: $seconds).keyboardType(.numberPad)
              Button("Save") {
                if let value = Int(seconds) { save(.timeoutSeconds(value)) }
              }.disabled(!(1...1200).contains(Int(seconds) ?? 0))
              if task.overrides.timeoutSeconds != nil {
                Button("Use default (\(task.defaults.timeoutSeconds ?? limit) s)") {
                  save(.timeoutSeconds(nil))
                }
              }
              Button("Cancel", role: .cancel) {}
            } message: {
              Text("Enter a duration from 1 to 1,200 seconds.")
            }
          }
          if task.fields.contains("max_attempts"), let attempts = task.defaults.maxAttempts {
            Picker("Attempts", selection: selection(task.overrides.maxAttempts, ModelChange.maxAttempts)) {
              Text("Default · \(attempts)").tag(nil as Int?)
              ForEach(1...3, id: \.self) { Text(String($0)).tag(Optional($0)) }
            }
          }
        } header: {
          Text("Advanced")
        } footer: {
          if task.fields.contains("shell") {
            Text("Full access in Accounts & automation → Models & access sets the limit for shell commands.")
          }
        }

        if task.overrides.customized {
          Button("Reset task to defaults") { confirmingReset = true }
            .confirmationDialog(
              "Reset \(task.title)?", isPresented: $confirmingReset, titleVisibility: .visible
            ) {
              Button("Reset to defaults", role: .destructive) { save(nil) }
            } message: {
              if task.defaults.shell == true && task.effective.shell != true {
                Text("This also restores shell access. Commands can change files or send messages on your server.")
              } else {
                Text("Only this task’s overrides will be removed.")
              }
            }
        }
      } else {
        Text(session.catalogueProblem ?? "Task unavailable.").foregroundStyle(Ink.warning)
        Button("Refresh models") { Task { await session.loadModels() } }
      }
    }
    .navigationTitle(task?.title ?? "Model settings")
    .navigationBarTitleDisplayMode(.inline)
    .scrollContentBackground(.hidden).background(Ink.canvas)
    .disabled(session.changingModel)
    .overlay(alignment: .top) {
      if session.changingModel { LoadingMark().accessibilityLabel("Saving").padding().glass() }
    }
    .task(id: task?.effective.provider) {
      if task?.effective.provider == "studio" && task?.fields.contains("reasoning") == true {
        await session.loadStudio()
      }
    }
    .alert(
      "Couldn’t change model settings",
      isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })
    ) { Button("OK") {} } message: { Text(issue ?? "") }
    .confirmationDialog("Allow server commands?", isPresented: $grantingShell, titleVisibility: .visible) {
      Button("Allow", role: .destructive) { save(.shell(pendingShell)) }
    } message: {
      Text("Commands run with your server account’s permissions. They can change files and send messages.")
    }
  }

  @ViewBuilder private func model(_ task: ModelTask, _ catalogue: ModelCatalogue) -> some View {
    if task.fields.contains("model") {
      let standard = catalogue.lookup(task.defaults.model)?.name ?? task.defaults.model ?? "Unavailable"
      let source = task.sources["model"] == "Environment" ? "Server" : "Default"
      Picker("Model", selection: selection(task.overrides.model, ModelChange.model)) {
        Text("\(source) · \(standard)").tag(nil as String?)
        if let id = task.overrides.model, catalogue.lookup(id) == nil {
          Text("\(id) · unavailable").tag(Optional(id))
        }
        ForEach(catalogue.models) { option in
          Text(option.name).tag(Optional(option.id))
        }
      }
      .accessibilityIdentifier("Task model")
      if catalogue.lookup(task.effective.model) == nil {
        Text("This model is unavailable. Choose a different model.").foregroundStyle(Ink.warning)
      }
    } else if let model = task.effective.model, task.effective.provider != "auto" {
      LabeledContent(task.sources["model"] == "Environment" ? "Server model" : "Model", value: model)
    }
  }

  @ViewBuilder private func reasoning(_ task: ModelTask, _ catalogue: ModelCatalogue) -> some View {
    let studio = task.effective.provider == "studio"
    let choice = studio ? session.studioModel : catalogue.lookup(task.effective.model)
    if let choice, !choice.efforts.isEmpty {
      Picker("Reasoning", selection: selection(task.overrides.reasoning, ModelChange.reasoning)) {
        Text("Default · " + effortLabel(task.defaults.reasoning ?? choice.standard)).tag(nil as String?)
        if let level = task.overrides.reasoning, !choice.efforts.contains(level) {
          Text("\(level) · unavailable").tag(Optional(level))
        }
        ForEach(choice.efforts, id: \.self) { level in
          Text(effortLabel(level)).tag(Optional(level))
        }
      }
    } else if studio && choice == nil {
      if let issue = session.studioProblem {
        Button(issue + " Retry") { Task { await session.loadStudio() } }
      } else {
        WorkingLabel(title: "Checking reasoning levels")
      }
    }
  }

  private func selection<Value>(
    _ value: Value?, _ change: @escaping (Value?) -> ModelChange
  ) -> Binding<Value?> {
    Binding(get: { value }, set: { selected in
      let edit = change(selected)
      if case .shell(let next) = edit, task?.effective.shell != true,
        (next ?? task?.defaults.shell) == true
      {
        pendingShell = next
        grantingShell = true
      } else {
        save(edit)
      }
    })
  }

  private func setting(
    _ label: String, _ value: Bool?, _ standard: Bool?, _ change: @escaping (Bool?) -> ModelChange
  ) -> some View {
    Picker(label, selection: selection(value, change)) {
      Text(standard == true ? "Default · On" : "Default · Off").tag(nil as Bool?)
      Text("On").tag(Optional(true))
      Text("Off").tag(Optional(false))
    }
  }

  private func save(_ change: ModelChange?) {
    issue = nil
    Task {
      do { try await session.changeModel(taskID, change: change) }
      catch { issue = error.localizedDescription }
    }
  }
}
