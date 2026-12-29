import ParallaxLogic
import SwiftUI

struct DailyWords: View {
  let deck: RecallDeck
  let keep: ([ExpressionCard]) -> Void
  @Environment(Session.self) private var model
  @Environment(\.scenePhase) private var phase
  @AppStorage("motJusteSkips") private var skipped = Data()
  @State private var showing = false
  @State private var selection: Set<String> = []
  @State private var batch: Batch?
  @State private var changing: Bool?
  @State private var failure: String?
  @State private var request: UUID?

  private struct Batch: Decodable, Sendable {
    let suggestions: [ExpressionSuggestion]
    let enabled: Bool
    let status: String
    var preparing: Bool { status == "waiting" || status == "preparing" }
  }

  private struct Pick: Identifiable {
    let card: ExpressionCard
    let source: String
    var id: String { card.id }
  }

  private var hidden: Set<String> {
    (try? JSONDecoder().decode(Set<String>.self, from: skipped)) ?? []
  }

  private var available: [Pick] {
    var seen = hidden.union(deck.cards.map(\.id))
    return (batch?.suggestions ?? []).compactMap { suggestion in
      guard let card = suggestion.card?.exercise, seen.insert(card.id).inserted else { return nil }
      return Pick(
        card: card,
        source: suggestion.source == "questions" ? "Bok questions" : "Saved and Discoveries")
    }
  }

  private var summary: String {
    if model.connection == nil { return "Offline" }
    if failure != nil { return "Check again" }
    guard let batch else { return "Checking" }
    let count = available.count
    if count > 0 { return "\(count) to review" }
    if !batch.enabled { return "Off" }
    if batch.status == "disabled" { return "Paused" }
    if batch.preparing { return "Preparing" }
    return batch.status == "error" ? "Unavailable" : "Up to date"
  }

  var body: some View {
    Button {
      showing = true
    } label: {
      HStack(spacing: Measure.inset) {
        Image(systemName: "sunrise").foregroundStyle(Ink.Data.water)
        Text("Daily suggestions").font(TypeStyle.label)
        Spacer(minLength: 0)
        Text(verbatim: summary).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        Image(systemName: "chevron.right").font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      }
      .frame(minHeight: Measure.hit).multilineTextAlignment(.leading)
      .padding(.horizontal, Measure.content).padding(.vertical, Measure.tight)
      .tile().contentShape(Rectangle())
    }
    .buttonStyle(.plain).accessibilityLabel("Daily suggestions").accessibilityValue(summary)
    .task(id: phase == .active ? model.connection : nil) {
      if phase == .active { await load() }
    }
    .task(id: changing) {
      if let changing { await load(changing) }
    }
    .onChange(of: model.connection) {
      showing = false
      batch = nil
      changing = nil
      failure = nil
    }
    .sheet(isPresented: $showing) { chooser }
    .onChange(of: showing) { if !showing { selection.removeAll() } }
  }

  private var chooser: some View {
    let picks = available
    let chosen = picks.filter { selection.contains($0.id) }.map(\.card)
    let dismissed = hidden
    let poll = batch?.preparing == true && phase == .active && changing == nil && failure == nil
    return NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Measure.content) {
          if let batch {
            Toggle(
              "Suggest words daily",
              isOn: Binding(
                get: { changing ?? batch.enabled }, set: { changing = $0 })
            )
            .disabled(changing != nil)
            Text(
              "Studio draws on your Bok questions, Saved and Discoveries. Suggestions stay for three days. Only words you add go into practice."
            )
            .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          }
          status
          if !picks.isEmpty {
            HStack {
              Text("Choose words").font(TypeStyle.headline)
              Spacer()
              Button(chosen.count == picks.count ? "Clear" : "Select all") {
                selection = chosen.count == picks.count ? [] : Set(picks.map(\.id))
              }.font(TypeStyle.detail).frame(minHeight: Measure.hit)
            }
            ForEach(picks) { item in option(item) }
          }
          if batch?.suggestions.contains(where: { item in
            guard let id = item.card?.exercise.id else { return false }
            return dismissed.contains(id)
          }) == true {
            Button("Restore skipped words") { skipped = Data() }
              .font(TypeStyle.detail).frame(minHeight: Measure.hit)
          }
        }
        .padding(Measure.gutter).frame(maxWidth: .infinity, alignment: .leading)
      }
      .readingPage()
      .safeAreaInset(edge: .bottom) {
        if !chosen.isEmpty {
          HStack {
            Button("Skip \(chosen.count)") {
              skipped = (try? JSONEncoder().encode(hidden.union(chosen.map(\.id)))) ?? skipped
              selection.removeAll()
            }.frame(minHeight: Measure.hit)
            Spacer()
            Button(chosen.count == 1 ? "Add 1 word" : "Add \(chosen.count) words") {
              keep(chosen)
              showing = false
            }.buttonStyle(.borderedProminent).tint(Ink.Data.water).foregroundStyle(Ink.canvas)
              .controlSize(.large)
          }
          .padding(.horizontal, Measure.gutter).padding(.vertical, Measure.gap)
          .background(Ink.reading)
        }
      }
      .refreshable { await load() }
      .navigationTitle("Daily suggestions").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("Done") { showing = false } }
      .task {
        if request == nil { await load() }
      }
      .task(id: poll) {
        guard poll else { return }
        for _ in 0..<18 {
          do { try await Task.sleep(for: .seconds(7)) } catch { return }
          if request == nil { await load() }
        }
      }
    }.tint(Ink.Data.water)
  }

  @ViewBuilder private var status: some View {
    if model.connection == nil {
      Text("Connect to your server to see suggestions. You can still practise saved words.")
    } else if let failure {
      Text(verbatim: failure).foregroundStyle(Ink.warning)
      Button("Check again") { Task { await load() } }.frame(minHeight: Measure.hit)
    } else if changing != nil || batch == nil {
      WorkingLabel(title: changing == nil ? "Checking for words" : "Saving your preference")
    } else if let batch, batch.enabled {
      if batch.preparing {
        WorkingLabel(title: "Preparing words. Pull to refresh or come back later.")
      } else if batch.status == "disabled" {
        Text("Daily suggestions need Studio and background work enabled on your server.")
      } else if batch.status == "error" {
        Text("Studio couldn’t prepare today’s suggestions.").foregroundStyle(Ink.warning)
      } else if batch.status == "empty" {
        Text("No new expressions stood out today.")
      } else if available.isEmpty {
        Text("You’re up to date. Check back tomorrow.")
      }
    }
  }

  private func option(_ item: Pick) -> some View {
    let selected = selection.contains(item.id)
    let word = item.card.expression
    return Button {
      if !selection.insert(item.id).inserted { selection.remove(item.id) }
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: Measure.inset) {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(selected ? Ink.Data.water : Ink.secondary).font(TypeStyle.title)
        VStack(alignment: .leading, spacing: Measure.tight) {
          Text(verbatim: word.phrase).font(TypeStyle.readingRow)
          Text(verbatim: word.meaning).foregroundStyle(Ink.passage).font(TypeStyle.body)
          Text(verbatim: item.source).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      .multilineTextAlignment(.leading).padding(Measure.content).tile().contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel("\(word.phrase). \(word.meaning) From \(item.source).")
      .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func load(_ enabled: Bool? = nil) async {
    guard let connection = model.connection, enabled != nil || changing == nil else { return }
    let id = UUID()
    request = id
    defer {
      if request == id {
        request = nil
        changing = nil
      }
    }
    do {
      let data = try enabled.map { try JSONEncoder().encode(["enabled": $0]) }
      let result: Batch = try await connection.fetch(
        "practice/suggestions", method: enabled == nil ? "GET" : "POST", json: data)
      guard !Task.isCancelled, request == id, model.connection == connection else { return }
      batch = result
      selection.formIntersection(available.map(\.id))
      failure = nil
    } catch {
      guard !Task.isCancelled, request == id, model.connection == connection else { return }
      failure = enabled == nil ? "Couldn’t refresh suggestions." : "Couldn’t confirm that change."
    }
  }
}
