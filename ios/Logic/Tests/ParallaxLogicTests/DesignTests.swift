import Foundation
import ParallaxLogic
import Testing

private func luminance(_ color: InkRole) -> Double {
  func channel(_ shift: Int) -> Double {
    let value = Double((color.rawValue >> shift) & 255) / 255
    return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
  }
  return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
}

@Test(arguments: [InkRole.canvas, .reading, .card, .message, .raised])
func textAndStatusRemainLegible(_ surface: InkRole) {
  let roles: [InkRole] = [.text, .secondary, .accent, .passage, .success, .danger, .warning, .water, .figureHighlight]
  for role in roles {
    let ratio = (luminance(role) + 0.05) / (luminance(surface) + 0.05)
    #expect(ratio >= 4.5, "\(role) on \(surface) has ratio \(ratio)")
  }
}

@Test func motionHasAReducedVariant() {
  for step in Timing.allCases {
    let regular = step.seconds(reduceMotion: false)
    let reduced = step.seconds(reduceMotion: true)
    #expect(reduced >= 0 && reduced <= 0.12 && reduced < regular)
  }
  #expect(Timing.typing.seconds(reduceMotion: true) == 0)
  #expect(Timing.tap.seconds(reduceMotion: false) < Timing.layer.seconds(reduceMotion: false))
}
