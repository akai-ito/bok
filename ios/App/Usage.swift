import Charts
import SwiftUI

struct Usage: Decodable, Identifiable, Sendable {
  let engine: String
  let calls, errors, cancelled, inputs, outputs, cached: Int
  let seconds: Double
  let first, cost: Double?
  var id: String { engine }
  var color: Color {
    switch engine {
    case "decider": Ink.Data.decider
    case "studio": Ink.Data.studio
    case "web", "research": Ink.Data.web
    default: Ink.Data.hosted
    }
  }
}

struct UsagePage: View {
  @Environment(Session.self) private var model
  @State private var days = 7
  @State private var rows: [Usage] = []
  @State private var note = ""
  @State private var busy = true
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        Picker("Range", selection: $days) {
          Text("Today").tag(1)
          Text("7 days").tag(7)
          Text("30 days").tag(30)
        }.pickerStyle(.segmented)
        if !note.isEmpty { Text(note).foregroundStyle(Ink.warning) }
        if busy { WorkingLabel(title: "Loading usage") }
        if !busy && rows.isEmpty && note.isEmpty {
          ContentUnavailableView("No activity yet", systemImage: "chart.bar")
        }
        if !rows.isEmpty {
          let count = rows.reduce(0) { $0 + $1.calls }
          VStack(alignment: .leading, spacing: 12) {
            Text("Model calls").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
            Text(count.formatted()).font(.largeTitle.weight(.medium))
              .monospacedDigit()
            GeometryReader { g in
              HStack(spacing: 0) {
                ForEach(rows) { r in
                  r.color.frame(width: g.size.width * CGFloat(r.calls) / CGFloat(max(count, 1)))
                }
              }.clipShape(Capsule())
            }.frame(height: 9)
          }
          ForEach(rows) { r in
            VStack(alignment: .leading, spacing: 14) {
              HStack {
                Circle().fill(r.color).frame(width: 8, height: 8)
                Text(r.engine == "web" ? "With web search" : r.engine.capitalized).font(
                  TypeStyle.headline)
                Spacer()
                Text("\(r.calls.formatted()) calls").foregroundStyle(.secondary)
              }
              if r.engine == "research" {
                VStack(alignment: .leading, spacing: 4) {
                  Text("Codex web research for Discoveries")
                  if let current = model.catalogue?.defaults["discovery"] {
                    Text("Current model · " + (model.catalogue?.lookup(current)?.name ?? current))
                  }
                }.font(TypeStyle.caption).foregroundStyle(Ink.secondary)
              } else if r.engine == "studio" {
                Text("Includes private topic selection and categorisation on Mac Studio.")
                  .font(TypeStyle.caption).foregroundStyle(Ink.secondary)
              }
              Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 12) {
                GridRow {
                  number("Input", r.inputs.formatted())
                  number("Output", r.outputs.formatted())
                  number("Cached", r.cached.formatted())
                }
                GridRow {
                  number("First result", seconds(r.first))
                  number("Total avg.", seconds(r.seconds))
                  number("Errors", String(r.errors))
                }
              }
              if r.cancelled > 0 {
                Text("\(r.cancelled) cancelled").font(TypeStyle.caption).foregroundStyle(.secondary)
              }
              if let cost = r.cost {
                LabeledContent("Estimated", value: cost.formatted(.currency(code: "USD")))
              }
            }.padding(16).tile()
          }
          Text(
            "UTC days. Timings include routing. Estimates appear only when a rate is configured."
          ).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
        }
      }.padding(20)
    }.refreshable { await load() }.task(id: days) { await load() }
  }
  func number(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption).foregroundStyle(Ink.secondary)
      Text(value).font(.body.monospacedDigit()).minimumScaleFactor(0.65).lineLimit(1)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  func seconds(_ n: Double?) -> String {
    n.map { $0.formatted(.number.precision(.fractionLength(2))) + " s" } ?? "—"
  }
  func load() async {
    busy = true
    rows = []
    note = ""
    defer { if !Task.isCancelled { busy = false } }
    guard let c = model.connection else {
      note = "Connect a server in Settings."
      return
    }
    do {
      let result: [Usage] = try await c.fetch("usage", params: ["days": String(days)])
      if !Task.isCancelled { rows = result }
    } catch { if !Task.isCancelled { note = error.localizedDescription } }
  }
}
