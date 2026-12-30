import ParallaxLogic
import SwiftUI

struct ReasoningSlider: View {
  let labels: [String]
  @Binding var selection: Int
  var preview = false
  private var level: Int { min(max(0, selection), labels.count - 1) }
  @Environment(\.reducedMotion) private var reduce

  private func select(_ next: Int) {
    if labels.indices.contains(next), next != level { selection = next }
  }

  var body: some View {
    if !labels.isEmpty {
      VStack(alignment: .leading, spacing: Measure.gap) {
        HStack(alignment: .firstTextBaseline) {
          Text("Reasoning").font(TypeStyle.label)
          Spacer()
          Text(labels[level]).font(TypeStyle.detail).foregroundStyle(Ink.primary)
            .contentTransition(reduce ? .identity : .opacity)
            .animation(Rhythm.tap(reduce), value: level)
        }
        .accessibilityHidden(labels.count > 1)
        if labels.count > 1 {
          GeometryReader { proxy in
            let size = 32.0
            let track = LevelTrack(count: labels.count, width: proxy.size.width, thumb: size)
            let x = track.center(level)
            ZStack(alignment: .leading) {
              Capsule().fill(Ink.selectedTab).frame(height: 5).padding(.horizontal, size / 2)
              Capsule().fill(Ink.primary).frame(width: max(0, x - size / 2), height: 5).offset(
                x: size / 2)
              ForEach(labels.indices, id: \.self) { i in
                Circle().fill(i <= level ? Ink.primary : Ink.secondary)
                  .frame(width: 4, height: 4)
                  .offset(x: track.center(i) - 2, y: 20)
              }
              Capsule().fill(Ink.primary).frame(width: size, height: 23)
                .shadow(color: Ink.canvas.opacity(0.22), radius: 3, y: 1)
                .offset(x: x - size / 2)
            }
            .animation(Rhythm.tap(reduce), value: level)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .onTapGesture { point in select(track.index(at: point.x)) }
            .simultaneousGesture(
              DragGesture(minimumDistance: 8).onChanged { drag in
                guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                select(track.index(at: drag.location.x))
              })
          }
          .frame(height: Measure.hit + Measure.gap)
          .accessibilityRepresentation {
            Slider(
              value: Binding(get: { Double(level) }, set: { select(Int($0.rounded())) }),
              in: 0...Double(labels.count - 1), step: 1
            ) {
              Text(preview ? "Response effort preview" : "Reasoning level")
            }.accessibilityValue(Text(labels[level]))
          }
          .sensoryFeedback(Feedback.selection, trigger: level)
          HStack(alignment: .top) {
            Text(labels[0])
            Spacer()
            Text(labels[labels.count - 1])
          }.font(TypeStyle.caption).foregroundStyle(Ink.secondary).accessibilityHidden(true)
        }
      }.padding(Measure.content).tile()
    }
  }
}
