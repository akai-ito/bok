import SwiftUI

enum VoiceStyle {
  static let mint = Color(red: 0.65, green: 0.91, blue: 0.83)
  static let panel = Color(red: 0.12, green: 0.13, blue: 0.135)
  static let voices = ["sohee", "serena", "vivian", "ryan"]
  static let tones = ["warm", "natural", "bright"]
}

/// The same four targets stay in the same order when the conversation leaves the screen.
struct CallControls: View {
  let status: String
  let connectedAt: Date?
  let muted: Bool
  let canMute: Bool
  let speaker: Bool?
  let output: String?
  let externalOutput: Bool
  let audioPaused: Bool
  let mute: () -> Void
  let returnToCall: (() -> Void)?
  let route: () -> Void
  let end: () -> Void

  private var routeIcon: String {
    if audioPaused { return "play.fill" }
    if externalOutput { return "headphones" }
    return speaker == true ? "speaker.wave.3.fill" : "speaker.wave.1"
  }

  private var state: some View {
    VStack(spacing: 1) {
      HStack(spacing: 2) {
        if returnToCall != nil {
          Image(systemName: "arrow.uturn.backward").glyph(10).accessibilityHidden(true)
        }
        Text(status).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.78)
      }.foregroundStyle(audioPaused ? Ink.warning : muted ? Ink.primary : VoiceStyle.mint)
      if let connectedAt {
        Text(connectedAt, style: .timer).monospacedDigit().font(.caption2)
          .multilineTextAlignment(.center).foregroundStyle(Ink.secondary).lineLimit(1)
      }
    }.frame(minWidth: Measure.hit, maxWidth: .infinity, minHeight: Measure.hit)
      .dynamicTypeSize(...DynamicTypeSize.xLarge)
      .contentShape(Rectangle())
  }

  var body: some View {
    HStack(spacing: 0) {
      Button(action: mute) {
        icon(muted ? "mic.slash.fill" : "mic.fill", active: muted)
      }.accessibilityLabel(muted ? "Unmute" : "Mute")
        .disabled(!canMute)
      if let returnToCall {
        Button(action: returnToCall) { state }
          .accessibilityLabel("Return to call")
          .accessibilityValue(status)
      } else {
        state
      }
      Button(action: route) {
        icon(routeIcon, active: !audioPaused && speaker == true)
      }
      .accessibilityLabel(audioPaused ? "Resume call audio" : "Speaker")
      .accessibilityValue(output ?? "Connecting")
      .disabled(speaker == nil && !audioPaused)
      Button(action: end) {
        Image(systemName: "phone.down.fill").glyph(19).foregroundStyle(Ink.canvas)
          .frame(width: 36, height: 36).background(Ink.danger, in: Circle())
          .frame(width: Measure.hit, height: Measure.hit).contentShape(Rectangle())
      }.accessibilityLabel("End call")
    }
    .buttonStyle(.plain)
    .padding(2).frame(maxWidth: 244).glass(24)
    .sensoryFeedback(Feedback.selection, trigger: muted)
  }

  private func icon(_ symbol: String, active: Bool) -> some View {
    Image(systemName: symbol).glyph(17)
      .foregroundStyle(active ? Ink.canvas : Ink.primary)
      .frame(width: 36, height: 36).background(active ? Ink.primary : .clear, in: Circle())
      .frame(width: Measure.hit, height: Measure.hit).contentShape(Rectangle())
  }
}

struct StartCallButton: View {
  var compact = false
  let start: () -> Void
  @Environment(\.dynamicTypeSize) private var type

  var body: some View {
    let iconOnly = compact || type.isAccessibilitySize
    Button(action: start) {
      HStack(spacing: 7) {
        Image(systemName: "phone.fill").glyph(16)
        if !iconOnly { Text("Call Bok").font(TypeStyle.filter).lineLimit(1) }
      }.padding(.horizontal, iconOnly ? 0 : 15)
        .frame(minWidth: Measure.hit, minHeight: Measure.hit).glass(22)
    }.buttonStyle(.plain).accessibilityLabel("Call Bok")
  }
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
  enum Role { case plain, secondary }
  var role: Role = .secondary
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.subheadline.weight(.medium))
      .padding(.horizontal, role == .plain ? 4 : Measure.content)
      .frame(minHeight: Measure.hit)
      .foregroundStyle(Ink.primary)
      .background(role == .plain ? .clear : Ink.quietControl, in: Capsule())
      .contentShape(Capsule())
      .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.70 : 1)
  }
}
