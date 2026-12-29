import ParallaxLogic
import SwiftUI

/// A test keeps the selected words fixed, even if one of them graduates mid-round.
struct WordTest: View {
  let deck: RecallDeck
  let record: (ExpressionCard, Bool) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var allWords = false
  @State private var round: [ExpressionCard] = []
  @State private var index = 0
  @State private var passes: Set<String> = []

  private var count: Int { allWords ? deck.cards.count : deck.learning.count }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Measure.gutter) {
          if round.isEmpty {
            setup
          } else if index == round.count {
            summary
          } else {
            let card = round[index]
            HStack {
              Text(allWords ? "All words" : "Learning")
              Spacer()
              Text("\(index + 1) of \(round.count)").monospacedDigit()
            }.font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            RecallQuestion(card: card, last: index + 1 == round.count) { independent in
              if independent { passes.insert(card.id) }
              record(card, independent)
            } advance: {
              index += 1
            }
          }
        }.padding(Measure.gutter).frame(maxWidth: .infinity, alignment: .leading)
      }
      .id(index).scrollDismissesKeyboard(.interactively)
      .background(Ink.reading)
      .navigationTitle("Test yourself").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }.tint(Ink.Data.water)
  }

  @ViewBuilder private var setup: some View {
    Picker("Which words?", selection: $allWords) {
      Text("Learning").tag(false)
      Text("All words").tag(true)
    }.pickerStyle(.segmented)
    if count == 0 {
      Text(deck.cards.isEmpty ? "Keep a word first." : "All your words are mastered.")
        .font(TypeStyle.readingTitle)
      if !deck.cards.isEmpty {
        Button("Try all words") { allWords = true }.frame(minHeight: Measure.hit)
      }
    } else {
      Text("Find the right expression.").font(TypeStyle.readingTitle)
      Text(
        allWords
          ? "Includes mastered words. You can revisit them as often as you like."
          : "Practise any word you’re learning, even between lessons."
      )
      .foregroundStyle(Ink.passage)
      Button(count > 5 ? "Test five words" : count == 1 ? "Test one word" : "Test \(count) words") {
        start(limit: 5)
      }.buttonStyle(.borderedProminent).tint(Ink.Data.water).foregroundStyle(Ink.canvas)
        .controlSize(.large)
      if count > 5 {
        Button("Test all \(count)") { start(limit: count) }.frame(minHeight: Measure.hit)
      }
      VStack(alignment: .leading, spacing: Measure.gap) {
        Text("How mastery works").font(TypeStyle.headline)
        Text(
          "Recall a word without help on \(RecallScore.goal) different days to master it. Only your first try each day counts. A hint makes that try guided practice."
        ).lineSpacing(3)
        Text("Mastered words stay in All words. You can move them back from My words.")
      }.font(TypeStyle.detail).foregroundStyle(Ink.secondary)
    }
  }

  private func start(limit: Int) {
    passes = []
    index = 0
    round = Array(deck.test(allWords: allWords).prefix(limit))
  }

  @ViewBuilder private var summary: some View {
    Text("\(passes.count) of \(round.count) without help").font(TypeStyle.readingTitle)
    Text("You can repeat a test anytime. My words counts your first try each day.")
      .foregroundStyle(Ink.secondary)
    ForEach(round) { card in
      HStack(alignment: .firstTextBaseline, spacing: Measure.inset) {
        let passed = passes.contains(card.id)
        Image(systemName: passed ? "checkmark.circle" : "arrow.clockwise")
          .foregroundStyle(passed ? Ink.Data.water : Ink.secondary)
          .accessibilityLabel(passed ? "Recalled" : "Review again")
        VStack(alignment: .leading, spacing: Measure.tight) {
          Text(verbatim: card.expression.phrase).font(TypeStyle.headline)
          if !passed {
            Text(verbatim: card.expression.meaning).font(TypeStyle.detail).foregroundStyle(
              Ink.passage)
          }
        }
      }
    }
    Button("Another test") {
      round = []
      index = 0
    }
    .buttonStyle(.bordered).controlSize(.large)
  }
}

private struct RecallQuestion: View {
  let card: ExpressionCard
  let last: Bool
  let record: (Bool) -> Void
  let advance: () -> Void
  @State private var answer = ""
  @State private var hint = false
  @State private var choices: [ExpressionCard.Alternative] = []
  @State private var result: String?
  @State private var counts = false
  @FocusState private var focused: Bool

  private var word: ExpressionCard.Expression { card.expression }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gutter) {
      VStack(alignment: .leading, spacing: Measure.inset) {
        Text(verbatim: card.testPrompt)
          .font(.system(.title2, design: .serif)).lineSpacing(4)
          .accessibilityLabel(card.testPrompt.replacingOccurrences(of: "____", with: "blank"))
        Text(verbatim: card.testMeaning).foregroundStyle(Ink.passage)
          .accessibilityLabel(card.testMeaning.replacingOccurrences(of: "____", with: "blank"))
      }.frame(maxWidth: .infinity, alignment: .leading).padding(Measure.content).tile()
      if let result {
        feedback(result)
      } else {
        ask
      }
    }
  }

  @ViewBuilder private var ask: some View {
    if hint {
      Label(word.clue, systemImage: "lightbulb").font(TypeStyle.detail)
      Text("Guided practice").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
    }
    if choices.isEmpty {
      TextField("Your expression", text: $answer)
        .focused($focused).textInputAutocapitalization(.never).autocorrectionDisabled()
        .submitLabel(.done).onSubmit { check(answer) }
        .padding(Measure.content)
        .background(Ink.underlay, in: .rect(cornerRadius: Measure.content))
        .accessibilityIdentifier("Test answer")
      SayAnswer(text: $answer)
      Button("Check answer") { check(answer) }.buttonStyle(.borderedProminent).tint(Ink.Data.water)
        .foregroundStyle(Ink.canvas).controlSize(.large)
        .disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      Button(hint ? "Show choices" : "Give me a hint") {
        focused = false
        if hint {
          choices = card.choices.shuffled()
        } else {
          // Record help immediately so closing and restarting after a hint cannot earn credit.
          submit(independent: false)
          hint = true
        }
      }.frame(minHeight: Measure.hit)
      if !hint {
        Text(
          card.score.canCount(at: Date())
            ? "A hint makes this a guided attempt."
            : "You’ve already tested this word today. This round is for practice."
        )
        .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
    } else {
      ForEach(choices, id: \.phrase) { option in
        Button {
          check(option.phrase)
        } label: {
          Text(verbatim: option.phrase).frame(
            maxWidth: .infinity, minHeight: Measure.hit, alignment: .leading
          )
          .padding(.horizontal, Measure.content).padding(.vertical, Measure.tight)
          .background(Ink.underlay, in: .rect(cornerRadius: Measure.content))
          .contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
    }
  }

  private func submit(independent: Bool) {
    counts = card.score.canCount(at: Date())
    record(independent)
  }

  private func check(_ value: String) {
    guard result == nil else { return }
    let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return }
    focused = false
    if !hint { submit(independent: card.accepts(clean)) }
    result = clean
  }

  @ViewBuilder private func feedback(_ value: String) -> some View {
    let correct = card.accepts(value)
    let passed = correct && !hint
    VStack(alignment: .leading, spacing: Measure.gap) {
      Text(
        correct ? (hint ? "Found with help" : "Recalled without help") : "The missing expression"
      )
      .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      Text(verbatim: word.phrase).font(TypeStyle.readingTitle).foregroundStyle(Ink.Data.water)
      if !correct {
        if let other = card.alternative(for: value) {
          Text(verbatim: "“\(other.phrase)” · \(other.meaning)")
        } else {
          Text(verbatim: "You wrote “\(value)”. This test checks the saved expression.")
        }
      }
      Text(verbatim: word.example).lineSpacing(3)
      HearPhrase(label: "Hear the example", text: word.example)
      if card.score.mastered {
        Text("Still mastered.").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      } else if !counts {
        Text("Your first try today already counted.").font(TypeStyle.detail).foregroundStyle(
          Ink.secondary)
      } else if passed {
        let days = card.score.progress + 1
        Text(
          days == RecallScore.goal
            ? "Mastered. You’ll find this in All words."
            : "\(days) of \(RecallScore.goal) days towards mastery."
        )
        .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      } else {
        Text("Try without help tomorrow. Your earlier passes still count.")
          .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
    }
    Button(last ? "See results" : "Next word", action: advance)
      .buttonStyle(.bordered).controlSize(.large)
  }
}
