import ParallaxLogic
import SwiftUI

/// Fetch only prepared findings. Browsing a conversation never starts research.
@MainActor @Observable final class RelatedDiscoveries {
  private(set) var byOrigin: [String: [Item]] = [:]
  private var checked = Set<String>()
  private(set) var unavailable = false

  func load(_ ids: [String], in session: Session) async {
    guard !ids.isEmpty, let connection = session.connection else { return }
    // The home shelf is recent only. One batched request fills older gaps and
    // finds additional subjects in a message, including when paging backwards.
    let missing = ids.filter { !checked.contains($0) }
    for id in missing {
      byOrigin[id] = session.findings.filter { $0.meta?.discovery?.origins.contains(id) == true }
    }
    for start in stride(from: 0, to: missing.count, by: 40) {
      let batch = missing.dropFirst(start).prefix(40)
      do {
        let shelf: Shelf = try await connection.fetch(
          "discoveries", params: ["origins": batch.joined(separator: ",")])
        guard !Task.isCancelled, connection == session.connection else { return }
        for id in batch {
          byOrigin[id] = shelf.items.filter { $0.meta?.discovery?.origins.contains(id) == true }
          checked.insert(id)
        }
        unavailable = false
      } catch {
        guard !Task.isCancelled, connection == session.connection else { return }
        unavailable = true
        return
      }
    }
  }

  func changed(_ item: Item, state: String) {
    for origin in item.meta?.discovery?.origins ?? [] {
      guard var items = byOrigin[origin], let index = items.firstIndex(where: { $0.id == item.id })
      else { continue }
      if state == "dismissed" { items.remove(at: index) }
      else { items[index].meta?.state = state }
      byOrigin[origin] = items
    }
  }
}

struct DiscoveryCues: View {
  let index: RelatedDiscoveries
  let origin: String
  @State private var reading: Item?

  var body: some View {
    let entries = index.byOrigin[origin] ?? []
    Group {
      if let entry = entries.first, entries.count == 1 {
        cue(entry)
      } else if !entries.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: Measure.content) {
            ForEach(entries) { entry in cue(entry) }
          }
        }.scrollIndicators(.hidden)
      }
    }
    .sheet(item: $reading) { entry in
      NavigationStack {
        FindingPage(item: entry) { state in index.changed(entry, state: state) }
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Close discovery", systemImage: "xmark") { reading = nil }
            }
          }
      }
      .presentationDetents([.fraction(0.72), .large])
      .presentationDragIndicator(.visible)
    }
  }

  private func cue(_ entry: Item) -> some View {
    let topic = LibraryMarkdown.preview(entry.meta?.topic ?? entry.displayTitle)
    return Button { reading = entry } label: {
      HStack(spacing: Measure.tight) {
        Image(systemName: "sparkle.magnifyingglass")
        Text(verbatim: topic).lineLimit(2)
        Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true)
      }
      .font(TypeStyle.caption.weight(.medium)).foregroundStyle(Ink.Data.water)
      .padding(.horizontal, Measure.inset).padding(.vertical, Measure.gap)
      .background(Ink.Data.water.opacity(0.12), in: .rect(cornerRadius: Measure.inset))
      .multilineTextAlignment(.leading)
      .frame(minWidth: Measure.hit, minHeight: Measure.hit)
      .contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel("Discover \(topic)")
      .accessibilityHint("Opens the article without leaving this conversation")
  }
}
