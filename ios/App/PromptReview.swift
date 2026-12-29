import SwiftUI

private struct EditAnswer: Codable, Sendable {
  let question: String
  let answer: String
}

private struct EditRequest: Encodable, Sendable {
  let text: String
  let recipient: String
  let answers: [EditAnswer]
}

private struct EditResult: Decodable, Sendable {
  struct Question: Decodable, Sendable {
    var question: String
    var choices: [String]
  }
  struct Word: Decodable, Sendable {
    let original, term, meaning, example: String
  }
  let questions: [Question]
  let draft: String
  let assumptions: [String]
  let glossary: [Word]
  let practice: String
}

/// The editor owns a private draft until the user chooses a destination.
struct PromptReview: View {
  let original: String
  let autoReview: Bool
  let accept: (String, Bool) -> Void
  @Environment(Session.self) private var model
  @State private var text = ""
  @State private var recipient = "Bok"
  @State private var submitted = ""
  @State private var answers: [EditAnswer] = []
  @State private var replies: [String] = []
  @State private var result: EditResult?
  @State private var pending: UUID?
  @State private var problem: String?
  @State private var copied = false
  @State private var started = false
  @State private var speaking: Int?
  @FocusState private var writing: Bool

  private var questions: [EditResult.Question] { result?.questions ?? [] }
  private var ready: Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && text.unicodeScalars.count <= 12000
  }
  private func reset() {
    pending = nil
    problem = nil
    result = nil
    copied = false
    replies = []
    answers = []
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Measure.content) {
          if !questions.isEmpty {
            clarify
          } else {
            draft
          }
          if let problem { Text(problem).font(.subheadline).foregroundStyle(Ink.review) }
          if pending != nil {
            HStack {
              WorkingLabel(title: "Checking your wording on Studio")
              Spacer()
              Button("Stop") { pending = nil }
            }
          }
        }.padding(Measure.gutter)
      }
      .scrollDismissesKeyboard(.interactively)
      .background(Ink.reading)
      .navigationTitle(
        !questions.isEmpty ? "Clarify" : result == nil ? "Edit question" : "Mot juste"
      )
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Keep original") { accept(original, false) }
        }
        if writing {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { writing = false }
          }
        }
      }
      .safeAreaInset(edge: .bottom) {
        if questions.isEmpty && pending == nil {
          HStack {
            Button("Use text") { accept(text, false) }.buttonStyle(VoiceAction())
            Spacer()
            if recipient == "Bok" {
              Button("Send to Bok") { accept(text, true) }.buttonStyle(VoiceAction(role: .primary))
            } else {
              Button(copied ? "Copied" : "Copy") {
                UIPasteboard.general.string = text
                copied = true
              }.buttonStyle(VoiceAction(role: .primary))
            }
          }.disabled(!ready).padding(.horizontal, Measure.gutter).padding(.vertical, Measure.gap)
            .background(Ink.reading)
        }
      }
    }.tint(VoiceStyle.mint)
      .interactiveDismissDisabled()
      .onAppear {
        guard !started else { return }
        started = true
        text = original
        if autoReview { request() } else { writing = true }
      }
      .onChange(of: text) { copied = false }
      .task(id: pending) { if let pending { await refine(pending) } }
      .sheet(isPresented: Binding(get: { speaking != nil }, set: { if !$0 { speaking = nil } })) {
        StudioCapture(onFinish: hear, onEdit: hear, onCancel: { speaking = nil })
          .padding(Measure.gutter).presentationDetents([.medium, .large])
      }
  }

  @ViewBuilder private var draft: some View {
    Picker("Writing for", selection: $recipient) {
      ForEach(["Bok", "Another AI", "A person"], id: \.self) { Text($0).tag($0) }
    }.pickerStyle(.segmented).disabled(pending != nil)
      .onChange(of: recipient) {
        if result != nil {
          if text == result?.draft {
            // Retain decisions if the same brief is being adapted to a different audience.
            result = nil
            text = submitted
            pending = UUID()
          } else {
            reset()
          }
        }
      }
    TextField("Your question", text: $text, axis: .vertical)
      .focused($writing).lineLimit(5...14).font(.body).lineSpacing(4)
      .accessibilityIdentifier("Voice draft")
      .padding(Measure.content).tile().disabled(pending != nil)
    if text.unicodeScalars.count > 12000 {
      Text("Shorten the text to 12,000 characters.").foregroundStyle(Ink.review)
    }
    HStack {
      Button {
        request()
      } label: {
        Label("Refine", systemImage: "pencil.line")
      }.buttonStyle(VoiceAction()).disabled(!ready || pending != nil)
      Button {
        speaking = -1
      } label: {
        Label("Say more", systemImage: "mic")
      }.buttonStyle(VoiceAction(role: .plain)).disabled(pending != nil)
    }
    if original != text {
      DisclosureGroup("Original wording") {
        Text(verbatim: original).frame(maxWidth: .infinity, alignment: .leading).padding(
          .top, Measure.gap
        ).textSelection(.enabled)
      }
    }
    if let result {
      ForEach(result.assumptions, id: \.self) { item in
        Label(item, systemImage: "info.circle").font(.subheadline).foregroundStyle(Ink.passage)
      }
      if !result.glossary.isEmpty || !result.practice.isEmpty {
        DisclosureGroup("Why these words?") {
          ForEach(result.glossary.indices, id: \.self) { i in
            let word = result.glossary[i]
            VStack(alignment: .leading, spacing: Measure.gap) {
              Text(verbatim: word.original + " → " + word.term).font(.headline)
              Text(verbatim: word.meaning)
              Text(verbatim: word.example).italic().foregroundStyle(Ink.passage)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, Measure.content)
          }
          if !result.practice.isEmpty { Text(verbatim: result.practice).padding(.vertical) }
        }.textSelection(.enabled)
      }
    } else if pending == nil {
      Text(
        "Refine checks meaning and wording on Studio. Use text returns to the composer without sending."
      )
      .font(.footnote).foregroundStyle(Ink.secondary)
    }
  }

  @ViewBuilder private var clarify: some View {
    ForEach(questions.indices, id: \.self) { i in
      let item = questions[i]
      VStack(alignment: .leading, spacing: Measure.inset) {
        Text(verbatim: item.question).font(.headline).lineSpacing(3)
        ForEach(item.choices.indices, id: \.self) { j in
          let choice = item.choices[j]
          if !choice.lowercased().hasPrefix("something else") {
            Button {
              replies[i] = choice
            } label: {
              HStack {
                Image(systemName: replies[i] == choice ? "checkmark.circle.fill" : "circle")
                Text(verbatim: choice).multilineTextAlignment(.leading).foregroundStyle(Ink.primary)
                Spacer(minLength: 0)
              }.frame(minHeight: Measure.hit).contentShape(Rectangle())
            }
          }
        }
        HStack {
          TextField(
            "Your own answer",
            text: Binding(
              get: {
                guard replies.indices.contains(i), !item.choices.contains(replies[i]) else {
                  return ""
                }
                return replies[i]
              },
              set: { if replies.indices.contains(i) { replies[i] = $0 } }), axis: .vertical
          )
          .textFieldStyle(.roundedBorder)
          Button {
            speaking = i
          } label: {
            Image(systemName: "mic").frame(width: Measure.hit, height: Measure.hit)
          }.accessibilityLabel("Speak an answer")
        }
      }.padding(Measure.content).tile()
    }.disabled(pending != nil)
    Button("Apply answers") {
      pending = UUID()
    }.buttonStyle(VoiceAction(role: .primary))
      .disabled(
        pending != nil
          || replies.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    Button("Return to my wording") { reset() }.disabled(pending != nil)
    Text(verbatim: submitted).font(.subheadline).foregroundStyle(Ink.secondary)
  }

  private func hear(_ phrase: String) {
    defer { speaking = nil }
    guard let speaking else { return }
    if speaking < 0 {
      text += " " + phrase
    } else if replies.indices.contains(speaking) {
      replies[speaking] = phrase
    }
  }

  private func request() {
    writing = false
    reset()
    submitted = text
    pending = UUID()
  }

  private func refine(_ id: UUID) async {
    guard let connection = model.connection else {
      pending = nil
      problem = "Connect to Bok to refine."
      return
    }
    let latest = zip(questions, replies).map { EditAnswer(question: $0.question, answer: $1) }
    let data = EditRequest(text: submitted, recipient: recipient, answers: answers + latest)
    do {
      let update: EditResult = try await connection.fetch(
        "voice/refine", method: "POST", json: JSONEncoder().encode(data))
      guard !Task.isCancelled, pending == id, connection == model.connection else { return }
      problem = nil
      answers = data.answers
      result = update
      replies = Array(repeating: "", count: update.questions.count)
      if update.questions.isEmpty { text = update.draft }
      pending = nil
    } catch {
      guard !Task.isCancelled, pending == id else { return }
      pending = nil
      problem = "Studio couldn’t refine this. Your words are still here."
    }
  }
}
