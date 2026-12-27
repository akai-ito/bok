import SwiftUI

struct WorkingLabel: View {
  var title = "Working"
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var progress: CGFloat = -0.6
  var body: some View {
    Text(title).font(.subheadline).foregroundStyle(Color(0x98989a))
      .overlay {
        if !reduce {
          LinearGradient(
            colors: [.clear, .white.opacity(0.85), .clear],
            startPoint: .init(x: progress - 0.45, y: 0.5),
            endPoint: .init(x: progress + 0.45, y: 0.5)
          )
          .mask(Text(title).font(.subheadline))
          .allowsHitTesting(false)
        }
      }
      .onAppear {
        if !reduce {
          withAnimation(.linear(duration: 1.48).repeatForever(autoreverses: false)) {
            progress = 1.6
          }
        }
      }
      .accessibilityLabel(title)
  }
}

struct CheckableAnswer: View {
  let panel: Panel
  let turnID: UUID
  let streaming: Bool
  @Environment(Session.self) private var model
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var undo: Set<Int>?
  @State private var generation = UUID()
  @State private var taps = 0
  private var checked: Set<Int> { model.checks[turnID] ?? [] }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(panel.title).font(.headline).tracking(-0.3).accessibilityAddTraits(.isHeader)
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          if streaming {
            WorkingLabel(title: "Adding items")
          } else {
            Text("\(checked.count) of \(panel.items.count) collected")
              .monospacedDigit().contentTransition(.numericText())
              .font(.subheadline).foregroundStyle(Ink.secondary)
          }
          Spacer()
          Button(undo == nil ? "Reset" : "Undo") {
            taps += 1
            if let undo {
              model.checks[turnID] = undo
              self.undo = nil
            } else {
              undo = checked
              model.checks[turnID] = []
              generation = UUID()
            }
          }.frame(minWidth: 44, minHeight: 44).font(.subheadline.weight(.medium))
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
            if !selection.insert(index).inserted { selection.remove(index) }
            model.checks[turnID] = selection
          } label: {
            CheckRow(point: point, selected: checked.contains(index))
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
      }.padding(.horizontal, 16).padding(.top, 5).padding(.bottom, 11)
        .background(Ink.surface)
        .clipShape(.rect(cornerRadius: 21))
        .overlay(
          RoundedRectangle(cornerRadius: 21).stroke(Ink.border, lineWidth: 0.7).allowsHitTesting(
            false))
    }
    .animation(reduce ? nil : .smooth(duration: 0.2), value: checked)
    .animation(reduce ? nil : .smooth(duration: 0.21), value: streaming)
    .animation(reduce ? nil : .smooth(duration: 0.20), value: panel.items.count)
    .sensoryFeedback(.selection, trigger: taps)
    .task(id: generation) {
      guard undo != nil else { return }
      try? await Task.sleep(for: .seconds(5))
      if !Task.isCancelled { undo = nil }
    }
  }
}

private struct CheckRow: View {
  let point: Panel.Point
  let selected: Bool
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 11) {
      Image(systemName: selected ? "checkmark.circle.fill" : "circle")
        .font(.system(size: 21, weight: .regular))
        .foregroundStyle(selected ? Ink.primary : Color(0x67676b))
        .contentTransition(.symbolEffect(.replace))
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          item.fixedSize()
          detail.fixedSize()
        }
        VStack(alignment: .leading, spacing: 4) {
          item
          detail
        }
      }
      Spacer(minLength: 0)
    }.frame(minHeight: 44).contentShape(Rectangle())
  }
  private var item: some View {
    Text(point.label).strikethrough(selected)
      .foregroundStyle(selected ? Ink.secondary : Ink.primary)
      .multilineTextAlignment(.leading)
  }
  @ViewBuilder private var detail: some View {
    if let quantity = point.quantity {
      Text(quantity).font(.subheadline).foregroundStyle(Ink.secondary).multilineTextAlignment(
        .leading)
    }
  }
}
