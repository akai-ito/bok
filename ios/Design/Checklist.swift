import ParallaxLogic
import SwiftUI

struct CheckableAnswer: View {
  let panel: Panel
  let streaming: Bool
  @Binding var checked: Set<Int>
  @Environment(\.reducedMotion) private var reduce
  @State private var undo: Set<Int>?
  @State private var generation = UUID()
  @State private var taps = 0
  @State private var added = false
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(panel.title).font(TypeStyle.headline).tracking(-0.3).accessibilityAddTraits(.isHeader)
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          if streaming {
            WorkingLabel(title: "Adding items")
          } else {
            Text("\(checked.count) of \(panel.items.count) collected")
              .monospacedDigit().contentTransition(.numericText())
              .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
          }
          Spacer()
          Button(undo == nil ? "Reset" : "Undo") {
            taps += 1
            added = undo != nil
            if let undo {
              checked = undo
              self.undo = nil
            } else {
              undo = checked
              checked = []
              generation = UUID()
            }
          }.frame(minWidth: Measure.hit, minHeight: Measure.hit).font(.subheadline.weight(.medium))
            .disabled(checked.isEmpty && undo == nil)
        }
        GeometryReader { rect in
          Capsule().fill(.white.opacity(0.08))
            .overlay(alignment: .leading) {
              Capsule().fill(.white.opacity(0.9))
                .frame(
                  width: streaming
                    ? 0
                    : rect.size.width * CGFloat(checked.count)
                      / CGFloat(max(1, panel.items.count)))
            }
        }.frame(height: 3).padding(.bottom, 7)
        ForEach(panel.items.indices, id: \.self) { index in
          let point = panel.items[index]
          if let group = point.group, index == 0 || panel.items[index - 1].group != group {
            Text(group).font(.footnote.weight(.medium)).foregroundStyle(Ink.secondary)
              .padding(.top, 12).padding(.bottom, 4)
          }
          Button {
            taps += 1
            undo = nil
            var selection = checked
            added = selection.insert(index).inserted
            if !added { selection.remove(index) }
            checked = selection
          } label: {
            CheckRow(
              label: point.label, quantity: point.quantity, selected: checked.contains(index))
          }.buttonStyle(.plain)
            .accessibilityLabel(point.label)
            .accessibilityIdentifier("Item " + String(index + 1))
            .accessibilityValue(
              [point.quantity, checked.contains(index) ? "Collected" : "To collect"].compactMap {
                $0
              }.joined(separator: ", ")
            )
            .accessibilityAddTraits(checked.contains(index) ? .isSelected : [])
            .transition(.opacity)
        }
      }.padding(.horizontal, Measure.content).padding(.top, 5).padding(.bottom, 11).tile()
    }
    .animation(Rhythm.tap(reduce), value: checked)
    .animation(Rhythm.tap(reduce), value: streaming)
    .animation(Rhythm.tap(reduce), value: panel.items.count)
    .sensoryFeedback(trigger: taps) { _, _ in added ? Feedback.check : Feedback.release }
    .task(id: generation) {
      guard undo != nil else { return }
      try? await Task.sleep(for: .seconds(5))
      if !Task.isCancelled { undo = nil }
    }
  }
}
