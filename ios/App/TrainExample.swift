import SwiftUI

struct TrainExample: View {
  static let title = "The last train home"
  @State private var step = 0.0

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      Text(Self.title).font(.title.weight(.medium)).tracking(-0.7)
      Text("Look at these two for a second. Then take half a step to the right.").lineSpacing(4)
      scene
      VStack(alignment: .leading, spacing: 4) {
        Text("Step to the right").font(.subheadline.weight(.medium))
        Slider(value: $step, in: 0...113, step: 1).tint(.white).accessibilityLabel("Step to the right")
      }.padding(.horizontal, 16).padding(.vertical, 14).tile()
      Text("Now step back. Can you still see two strangers?")
        .foregroundStyle(Ink.secondary).lineSpacing(4)
    }
  }

  private var scene: some View {
    Canvas { context, size in
      typealias Paint = Ink.Figure
      let scale = size.width / 320
      context.scaleBy(x: scale, y: scale)

      func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Color) {
        context.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(color))
      }
      func dot(_ x: Double, _ y: Double, _ d: Double, _ color: Color) {
        let bounds = CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d)
        context.fill(Path(ellipseIn: bounds), with: .color(color))
      }

      rect(0, 21, 320, 176, Paint.blue.opacity(0.13))
      rect(0, 115, 320, 41, Paint.muted.opacity(0.35))
      rect(0, 156, 320, 6, Paint.muted)
      rect(86, 149, 44, 47, Paint.ink)
      rect(190, 149, 44, 47, Paint.ink)
      for (x, side, coat) in [(106.0, -1.0, Paint.teal), (214.0, 1.0, Paint.rose)] {
        rect(x - 24, 90, 48, 62, coat)
        dot(x, 94, 48, coat)
        dot(x, 61, 38, Paint.gold)
        dot(x + side * 18, 64, 8, Paint.gold)
        dot(x + side * 12, 59, 3, Paint.ink)
        for i in 0..<20 {
          dot(x - side * (15 + 1.4 * Double(i)), 103 + 1.9 * Double(i), 15, coat)
        }
      }
      for i in 0..<9 {
        dot(152 + 2 * Double(i), 142 + 3 * sin(0.4 * Double(i)), 11, Paint.gold)
      }
      var fingers = Path()
      fingers.move(to: CGPoint(x: 154, y: 139))
      fingers.addLine(to: CGPoint(x: 164, y: 143))
      context.stroke(fingers, with: .color(Paint.ink.opacity(0.55)), lineWidth: 1.5)

      for x in [132 - step, 358 - step] {
        rect(x, 0, 56, 225, Paint.ink)
        rect(x + 2, 0, 3, 225, Paint.muted)
        rect(x + 50, 0, 2, 225, Paint.muted)
      }
      rect(0, 196, 320, 5, Paint.muted)
      rect(0, 17, 320, 4, Paint.muted)
    }
    .aspectRatio(320.0 / 225, contentMode: .fit).background(Ink.canvas).clipped()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Two passengers sit on a train. Moving right reveals their joined hands behind a pillar.")
    .accessibilityAddTraits(.isImage)
  }
}
