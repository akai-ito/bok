import ParallaxLogic
import SwiftUI

extension RecallDeck {
  fileprivate static var starters: RecallDeck {
    .init(cards: [
      .init(
        thought: "It works, but it feels like they only remembered it at the very end.",
        expression: .init(
          phrase: "Afterthought", meaning: "Something added late or given too little attention.",
          challenge:
            "The exhibition was excellent. The audio guide felt rushed. How would you describe the contrast?",
          example: "The exhibition was excellent, but the audio guide felt like an afterthought.",
          clue: "Think about when the idea occurred to someone.",
          alternatives: [
            .init(
              "Oversight", "Something missed altogether. Here they did remember it, just late."),
            .init("Compromise", "A trade between competing needs. Nothing here suggests a trade."),
          ])),
      .init(
        thought: "The route was different from the planned one. It might even have saved us time.",
        expression: .init(
          phrase: "Deviation", meaning: "A departure from an expected course.",
          challenge: "Ask a courier to tell you if a delivery slips outside its agreed time.",
          example: "Let me know about any deviation from the delivery schedule.",
          clue: "The word describes a change of course without judging the outcome.",
          alternatives: [
            .init("Delay", "A delay costs time. This change may have saved time."),
            .init(
              "Setback", "A setback hinders progress. We don’t know that the change did any harm."),
          ])),
      .init(
        thought:
          "I’m looking for the French expression for the word that captures exactly what I mean.",
        expression: .init(
          phrase: "Le mot juste", meaning: "The word or phrase that fits exactly.",
          challenge: "Describe a writer finding a more precise word than ‘lonely’.",
          example: "She tried ‘lonely’ and ‘isolated’ before she found le mot juste, ‘adrift’.",
          clue: "One of the phrases literally means ‘the right word’.",
          alternatives: [
            .init("Un bon mot", "A witty remark. A precise word doesn’t have to be witty."),
            .init("Déjà vu", "A feeling of having experienced something before."),
          ])),
    ])
  }
}

struct MotJuste: View {
  @AppStorage("motJuste") private var stored = Data()
  @State private var adding = false
  @State private var browsing = false
  @State private var testing = false
  @State private var now = Date()
  @State private var active: String?
  @Environment(\.scenePhase) private var scenePhase

  private var deck: RecallDeck {
    (try? JSONDecoder().decode(RecallDeck.self, from: stored)) ?? .starters
  }

  private var nextLesson: Date? {
    deck.learning.compactMap(\.next).filter { $0 > now }.min()
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: Measure.gutter) {
          practiceTools
          let cards = deck.ready(at: now)
          if let card = cards.first(where: { $0.id == active }) ?? cards.first {
            WordRound(card: card) {
              review(card, $0)
            } postpone: {
              update { $0.postpone(card, at: Date()) }
            }.id(card.id).onAppear { active = card.id }
          } else {
            VStack(alignment: .leading, spacing: Measure.content) {
              Text("That’s it for now.").font(.system(.title, design: .serif))
              if let next = nextLesson {
                Text("Next word \(next, format: .relative(presentation: .named)).")
                  .foregroundStyle(Ink.secondary)
              } else if !deck.cards.isEmpty {
                Text("You’ve mastered all your words. Revisit them in All words whenever you like.")
                  .foregroundStyle(Ink.secondary)
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }
          Divider()
          HStack {
            Button {
              adding = true
            } label: {
              Label("Find a word", systemImage: "text.magnifyingglass")
            }
            Spacer()
            Button {
              browsing = true
            } label: {
              Label("My words", systemImage: "books.vertical")
            }
          }.font(TypeStyle.detail).foregroundStyle(Ink.secondary).frame(minHeight: Measure.hit)
        }.padding(Measure.gutter).id("Start")
      }.scrollDismissesKeyboard(.interactively).onChange(of: active) {
        proxy.scrollTo("Start", anchor: .top)
      }
    }
    .background(Ink.underlay.opacity(0.55))
    .onChange(of: scenePhase) { if scenePhase == .active { now = Date() } }
    .task(id: nextLesson) {
      if let next = nextLesson {
        do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) } catch {
          return
        }
        now = Date()
      }
    }
    .toolbar {
      Button("Add a thought", systemImage: "plus") { adding = true }
    }
    .sheet(isPresented: $adding) {
      NewExpression(deck: deck) { card in
        update { $0.keep(card) }
        active = card.id
      }
    }
    .sheet(isPresented: $testing) {
      WordTest(deck: deck) { card, independent in
        update { $0.recordTest(card, independent: independent, at: Date()) }
      }
    }
    .sheet(isPresented: $browsing) {
      words
    }
  }

  private var practiceTools: some View {
    VStack(spacing: Measure.gap) {
      DailyWords(deck: deck) { cards in
        update { revised in for card in cards.reversed() { revised.keep(card) } }
      }
      Button {
        testing = true
      } label: {
        HStack(spacing: Measure.inset) {
          Image(systemName: "rectangle.stack").foregroundStyle(Ink.Data.water)
          Text("Test yourself").font(TypeStyle.label)
          Spacer()
          Text("\(deck.learning.count) learning").font(TypeStyle.detail)
            .foregroundStyle(Ink.secondary)
          Image(systemName: "chevron.right").font(TypeStyle.caption)
            .foregroundStyle(Ink.secondary)
        }
        .frame(minHeight: Measure.hit)
        .padding(.horizontal, Measure.content).padding(.vertical, Measure.tight)
        .tile().contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel("Test yourself")
        .accessibilityValue("\(deck.learning.count) learning")
    }
  }

  private var words: some View {
    NavigationStack {
      List {
        ForEach([false, true], id: \.self) { mastered in
          let cards = deck.cards.filter { $0.score.mastered == mastered }
          if !cards.isEmpty {
            Section(mastered ? "Mastered" : "Learning") {
              ForEach(cards) { card in
                DisclosureGroup {
                  Text(verbatim: card.expression.meaning)
                  Text(verbatim: card.expression.example).foregroundStyle(Ink.secondary)
                  if card.score.attempts > 0 {
                    Text(
                      "\(card.score.passed) of \(card.score.attempts) daily tests passed without help."
                    )
                    .font(TypeStyle.detail)
                  }
                  if mastered {
                    Button("Return to Learning") { update { $0.relearn(card) } }
                  }
                  Button("Forget this word", role: .destructive) { update { $0.forget(card) } }
                } label: {
                  VStack(alignment: .leading, spacing: Measure.tight) {
                    Text(verbatim: card.expression.phrase)
                    if !mastered {
                      Text("\(card.score.progress) of \(RecallScore.goal) days towards mastery")
                        .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
                    }
                  }
                }
              }
            }
          }
        }
      }
      .overlay {
        if deck.cards.isEmpty {
          ContentUnavailableView("No words yet", systemImage: "books.vertical")
        }
      }
      .navigationTitle("Your words").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("Done") { browsing = false } }
    }
  }

  private func update(_ change: (inout RecallDeck) -> Void) {
    var revised = deck
    change(&revised)
    if let data = try? JSONEncoder().encode(revised) {
      stored = data
      now = Date()
    }
  }

  private func review(_ card: ExpressionCard, _ used: Bool) {
    update { $0.review(card, recalled: used, at: Date()) }
  }
}

private struct WordRound: View {
  let card: ExpressionCard
  let finish: (Bool) -> Void
  let postpone: () -> Void
  @Environment(Session.self) private var model
  @Environment(\.reducedMotion) private var reduce
  @State private var choices: [ExpressionCard.Alternative] = []
  @State private var choice: ExpressionCard.Alternative?
  @State private var hint = false
  @State private var assisted = false
  @State private var writing = false
  @State private var sentence = ""
  @State private var request: String?
  @State private var feedback: FeedbackNote?
  @State private var problem = false
  @State private var comparing = false
  @FocusState private var focused: Bool
  private struct FeedbackNote: Decodable, Sendable {
    let fits: Bool
    let note: String
  }

  private var word: ExpressionCard.Expression { card.expression }
  private var found: Bool { choice?.phrase == word.phrase }
  private var clean: String { sentence.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var canCheck: Bool { (3...500).contains(clean.unicodeScalars.count) }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gutter) {
      if writing || (card.recalls > 0 && !assisted) {
        write
      } else {
        Text("Which expression fits best?").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        Text(verbatim: card.thought).font(.system(.title2, design: .serif)).lineSpacing(3)
        VStack(spacing: Measure.gap) {
          ForEach(choices, id: \.phrase) { option in
            let selected = option == choice
            Button {
              guard !found else { return }
              if option.phrase != word.phrase { assisted = true }
              withAnimation(Rhythm.tap(reduce)) { choice = option }
            } label: {
              HStack(spacing: Measure.content) {
                Text(verbatim: option.phrase).font(TypeStyle.headline)
                Spacer()
                if selected { Image(systemName: found ? "checkmark" : "arrow.uturn.backward") }
              }.frame(maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading)
                .padding(.horizontal, Measure.content).padding(.vertical, Measure.gap)
                .foregroundStyle(selected ? Ink.Data.water : Ink.primary)
                .background(
                  selected ? Ink.Data.water.opacity(0.12) : Ink.underlay,
                  in: .rect(cornerRadius: 18)
                )
                .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
          }
        }.allowsHitTesting(!found)
        if let choice {
          Text(verbatim: choice.meaning).lineSpacing(3)
        }
        if found {
          if word.phrase == "Le mot juste" {
            Text("French · /mo ʒyst/").foregroundStyle(Ink.secondary)
          }
          HearPhrase(
            label: "Hear it in context",
            text: word.phrase == "Le mot juste"
              ? "Le mot juste. Elle cherchait le mot juste pour exprimer cette idée."
              : word.example, language: word.phrase == "Le mot juste" ? "French" : "English")
          Button("Try it in a sentence") { writing = true }.buttonStyle(.bordered).controlSize(
            .large)
        } else if hint {
          Label(word.clue, systemImage: "lightbulb").font(TypeStyle.detail).foregroundStyle(
            Ink.passage)
        } else {
          Button("Give me a hint") {
            hint = true
            assisted = true
          }.frame(minHeight: Measure.hit)
            .font(TypeStyle.detail)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
      .tint(Ink.Data.water)
      .onAppear { if choices.isEmpty { choices = card.choices.shuffled() } }
      .task(id: request) {
        guard let attempt = request else { return }
        defer { request = nil }
        guard let c = model.connection else {
          problem = true
          return
        }
        let fields = [
          "phrase": word.phrase, "meaning": word.meaning, "challenge": word.challenge,
          "sentence": attempt,
        ]
        do {
          let note: FeedbackNote = try await c.fetch(
            "practice/check", method: "POST", json: JSONEncoder().encode(fields))
          if !Task.isCancelled, c == model.connection { feedback = note }
        } catch { if !Task.isCancelled { problem = true } }
      }
  }

  @ViewBuilder private var write: some View {
    if writing {
      Text(verbatim: word.phrase).font(.system(.title, design: .serif))
    } else {
      Text(verbatim: card.thought).font(.system(.title2, design: .serif))
      if request == nil && feedback == nil && !comparing {
        Button("Show choices") { assisted = true }.font(TypeStyle.detail)
          .frame(minHeight: Measure.hit)
      }
    }
    Text(verbatim: word.challenge).lineSpacing(3)
    TextField("Try one sentence", text: $sentence, axis: .vertical).lineLimit(3...8)
      .focused($focused).accessibilityIdentifier("Practice sentence")
      .padding(Measure.content).background(Ink.underlay, in: .rect(cornerRadius: Measure.content))
      .disabled(request != nil || comparing || feedback != nil)
    if let feedback {
      Text(verbatim: feedback.note).textSelection(.enabled)
      HearPhrase(label: "Hear feedback", text: feedback.note)
      if !feedback.fits {
        Button("Try another sentence") {
          self.feedback = nil
          assisted = true
          writing = true
          focused = true
        }
      }
      Button(feedback.fits ? "Next" : "Revisit later") { finish(feedback.fits && !assisted) }
        .buttonStyle(.bordered).controlSize(.large)
    } else if comparing {
      Text("One example with “\(word.phrase)”").font(TypeStyle.filter).foregroundStyle(
        Ink.secondary)
      Text(verbatim: word.example)
      Text("Self-comparison is ungraded. Only tests count towards mastery.")
        .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      Button("Review tomorrow", action: postpone).buttonStyle(.bordered).controlSize(.large)
      Button("Try again in 10 minutes") { finish(false) }.frame(minHeight: Measure.hit)
    } else if request != nil {
      WorkingLabel(title: "Reading your sentence")
    } else {
      if problem {
        Text("Studio couldn’t check this sentence. Your text is still here.").foregroundStyle(
          Ink.secondary)
      }
      SayAnswer(text: $sentence)
      if clean.unicodeScalars.count > 500 {
        Text("Keep it under 500 characters.").foregroundStyle(Ink.warning)
      }
      if model.connection != nil {
        Button("Check with Studio") {
          problem = false
          focused = false
          request = clean
        }
        .buttonStyle(.bordered).controlSize(.large).disabled(!canCheck)
      }
      Button(clean.isEmpty ? "I tried it aloud" : "Compare on my own") {
        focused = false
        comparing = true
      }
      .font(TypeStyle.detail).frame(minHeight: Measure.hit)
    }
  }
}

struct ExpressionSuggestion: Decodable, Sendable {
  let card: Word?
  let source: String?
  struct Word: Decodable, Sendable {
    let thought, phrase, meaning, challenge, example, clue: String
    let alternatives: [ExpressionCard.Alternative]
    var exercise: ExpressionCard {
      ExpressionCard(
        thought: thought,
        expression: .init(
          phrase: phrase, meaning: meaning, challenge: challenge, example: example, clue: clue,
          alternatives: alternatives))
    }
  }
}

private struct NewExpression: View {
  @Environment(Session.self) private var model
  @Environment(\.dismiss) private var dismiss
  let deck: RecallDeck
  let keep: (ExpressionCard) -> Void
  @FocusState private var focused: Bool
  @State private var thought = ""
  @State private var own = false
  @State private var selected: Set<String> = ["questions", "reading"]
  @State private var request: Data?
  @State private var problem: String?
  @State private var found: ExpressionCard?
  @State private var origin: String?
  @State private var avoided: [String] = []
  private let sources = ["questions", "messages", "mail", "reading"]
  private let names = [
    "questions": "Bok questions", "messages": "Messages", "mail": "Mail",
    "reading": "Saved and Discoveries", "typed": "Your thought",
  ]
  private var clean: String { thought.trimmingCharacters(in: .whitespacesAndNewlines) }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Measure.content) {
          if let found {
            Text(names[origin ?? ""] ?? "Practice").font(TypeStyle.detail).foregroundStyle(
              Ink.secondary)
            Text(verbatim: found.thought).font(.system(.title2, design: .serif))
            Button("Keep and try") {
              keep(found)
              dismiss()
            }.buttonStyle(.bordered).controlSize(.large)
            Button("Try a different idea") {
              avoided.append(found.id)
              self.found = nil
              find()
            }
            Button("Change sources") { self.found = nil }
          } else if request != nil {
            WorkingLabel(title: "Finding a useful expression")
          } else {
            Picker("Source", selection: $own) {
              Text("Recent activity").tag(false)
              Text("My own text").tag(true)
            }.pickerStyle(.segmented).onChange(of: own) { problem = nil }
            if own {
              TextField("Type or paste a thought", text: $thought, axis: .vertical)
                .focused($focused).accessibilityIdentifier("Practice thought")
                .lineLimit(3...8).padding(Measure.content)
                .background(Ink.underlay, in: .rect(cornerRadius: Measure.cardRadius))
              if !model.temporary, let turn = model.turns.last(where: { !$0.isUpdate }),
                !turn.question.isEmpty, thought.isEmpty
              {
                Button("Use my last question") { thought = turn.question }
              }
              if clean.unicodeScalars.count > 400 {
                Text("Choose up to 400 characters.").foregroundStyle(Ink.warning)
              }
            } else {
              ForEach(sources, id: \.self) { key in
                Toggle(
                  names[key] ?? key,
                  isOn: Binding(
                    get: { selected.contains(key) },
                    set: { value in
                      if value { selected.insert(key) } else { selected.remove(key) }
                    })
                ).frame(minHeight: Measure.hit)
              }
            }
            Text(
              own
                ? "Suggest sends only this thought and words to skip to the Studio."
                : "Studio checks up to five recent excerpts per selected source when you tap Suggest. Temporary chats are excluded."
            )
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            if let problem { Text(verbatim: problem) }
            Button("Suggest") { find() }.buttonStyle(.bordered).controlSize(.large)
              .disabled(own ? !(3...400).contains(clean.unicodeScalars.count) : selected.isEmpty)
          }
        }.padding(Measure.gutter).frame(maxWidth: .infinity, alignment: .leading)
      }.scrollDismissesKeyboard(.interactively)
        .background(Ink.canvas).navigationTitle("Find a word").navigationBarTitleDisplayMode(
          .inline
        )
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .task(id: request) {
          guard let data = request else { return }
          defer { request = nil }
          guard let c = model.connection else {
            problem = "Connect to your server first."
            return
          }
          do {
            let response: ExpressionSuggestion = try await c.fetch(
              "practice", method: "POST", json: data)
            guard !Task.isCancelled, c == model.connection else { return }
            if let card = response.card?.exercise {
              if deck.cards.contains(where: { $0.id == card.id }) {
                problem = "You already have that word. Try a different source."
              } else {
                origin = response.source
                found = card
              }
            } else {
              problem = "Nothing useful stood out. Try a different source or phrase."
            }
          } catch {
            if !Task.isCancelled { problem = "Studio couldn’t prepare a card. Try again." }
          }
        }
    }.tint(Ink.Data.water)
  }

  private func find() {
    struct Selection: Encodable {
      let thought: String?
      let sources: [String]
      let avoid: [String]
    }
    focused = false
    problem = nil
    request = try? JSONEncoder().encode(
      Selection(
        thought: own ? clean : nil, sources: own ? [] : selected.sorted(),
        avoid: Array((avoided.reversed() + deck.cards.map(\.id)).prefix(50))))
  }
}
