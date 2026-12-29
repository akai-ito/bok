import SwiftUI

enum VoiceStyle {
  static let mint = Color(red: 0.65, green: 0.91, blue: 0.83)
  static let panel = Color(red: 0.12, green: 0.13, blue: 0.135)
  static let voices = ["sohee", "serena", "vivian", "ryan"]
  static let tones = ["warm", "natural", "bright"]
}

extension View {
  func voicePanel() -> some View {
    self.padding(Measure.gutter)
      .background(VoiceStyle.panel, in: .rect(cornerRadius: 32))
      .overlay(RoundedRectangle(cornerRadius: 32).strokeBorder(Ink.border))
      .tint(VoiceStyle.mint)
  }
}

struct VoiceAction: ButtonStyle {
  enum Role { case plain, secondary, primary }
  var role: Role = .secondary
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.subheadline.weight(role == .primary ? .semibold : .medium))
      .padding(.horizontal, role == .plain ? 4 : Measure.content)
      .frame(minHeight: Measure.hit)
      .foregroundStyle(role == .primary ? Ink.canvas : Ink.primary)
      .background(
        role == .primary ? VoiceStyle.mint : role == .plain ? .clear : Ink.quietControl,
        in: Capsule()
      )
      .contentShape(Capsule())
      .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.70 : 1)
  }
}

/// Each bar records a real sample. Smooth neighbouring heights and let silence settle.
struct VoiceBars: View {
  let levels: [CGFloat]
  var quiet = false
  @Environment(\.reducedMotion) private var reduced

  var body: some View {
    HStack(spacing: 3) {
      ForEach(levels.indices, id: \.self) { i in
        let height = quiet || reduced ? 0 : levels[i]
        Capsule().fill(VoiceStyle.mint).frame(maxWidth: .infinity)
          .frame(height: 3 + height * 46)
      }
    }
    .frame(height: 58)
    .animation(reduced ? nil : .easeInOut(duration: 0.16), value: levels)
    .opacity(quiet ? 0.38 : 1)
    .accessibilityHidden(true)
  }
}
