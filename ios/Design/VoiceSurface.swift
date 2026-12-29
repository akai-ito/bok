import SwiftUI

enum VoiceStyle {
  static let mint = Color(red: 0.65, green: 0.91, blue: 0.83)
  static let sky = Color(red: 0.56, green: 0.77, blue: 1)
  static let blue = Color(red: 0.25, green: 0.41, blue: 0.80)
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
  var recording = false
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.subheadline.weight(role == .primary ? .semibold : .medium))
      .padding(.horizontal, role == .plain ? 4 : Measure.content)
      .frame(minHeight: Measure.hit)
      .foregroundStyle(role == .primary && !recording ? Ink.canvas : Ink.primary)
      .background(
        role == .primary
          ? (recording ? VoiceStyle.blue : VoiceStyle.mint)
          : role == .plain ? .clear : Ink.quietControl,
        in: Capsule()
      )
      .contentShape(Capsule())
      .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.70 : 1)
  }
}

/// Animate only the time axis. Interpolating heights would flatten rapid changes in speech.
private struct Waveform: Shape {
  let levels: [Float]
  let count: Int
  var position: Double
  var animatableData: Double {
    get { position }
    set { position = newValue }
  }

  func path(in rect: CGRect) -> Path {
    var path = Path()
    let step = max(3.6, rect.width / 144)
    let thickness = step * 0.43
    for offset in 0...(Int(rect.width / step) + 8) {
      let x = rect.maxX - (CGFloat(offset) + 0.5 - CGFloat(Double(count) - position)) * step
      guard x > 0, x < rect.maxX else { continue }
      let level = offset < levels.count ? CGFloat(levels[levels.count - 1 - offset]) : 0
      let h = thickness + (rect.height - thickness) * level
      path.addRoundedRect(
        in: CGRect(
          x: x - thickness / 2, y: rect.midY - h / 2,
          width: thickness, height: h),
        cornerSize: .init(width: thickness / 2, height: thickness / 2))
    }
    return path
  }
}

struct VoiceBars: View {
  let levels: [Float]
  var count = 0
  var quiet = false
  @Environment(\.reducedMotion) private var reduced
  @Environment(\.solidControls) private var solid

  var body: some View {
    Waveform(levels: reduced ? [] : levels, count: count, position: Double(count))
      .fill(solid ? Ink.secondary : VoiceStyle.sky.opacity(0.63))
      .frame(height: 26)
      .mask {
        if solid {
          Color.white
        } else {
          LinearGradient(
            stops: [
              .init(color: .clear, location: 0), .init(color: .white, location: 0.11),
              .init(color: .white, location: 0.90), .init(color: .clear, location: 1),
            ], startPoint: .leading, endPoint: .trailing)
        }
      }
      .animation(reduced ? nil : .linear(duration: 0.075), value: count)
      .opacity(quiet ? 0.36 : 1)
      .accessibilityHidden(true)
  }
}

/// Keep the original string and layout. Only the last few newly heard words light up.
struct VoiceWords: View {
  let text: String
  var settled = false
  @Environment(\.reducedMotion) private var reduced
  @Environment(\.solidControls) private var solid
  @State private var received = Date.distantPast
  @State private var fresh = 0
  @State private var animating = false

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animating || reduced || settled)) {
      time in
      Text(styled(age: time.date.timeIntervalSince(received)))
        .textSelection(.enabled)
    }
    .onChange(of: text, initial: true) { old, new in
      let oldWords = (old == new ? "" : old).split(whereSeparator: \.isWhitespace)
      let newWords = new.split(whereSeparator: \.isWhitespace)
      let same = zip(oldWords, newWords).prefix(while: { $0 == $1 }).count
      fresh = min(newWords.count - same, 6)
      received = Date()
    }
    .task(id: received) {
      guard !reduced, fresh > 0 else {
        animating = false
        return
      }
      animating = true
      do { try await Task.sleep(for: .milliseconds(1450)) } catch { return }
      animating = false
    }
  }

  private func styled(age: Double) -> AttributedString {
    var output = AttributedString(text)
    guard !settled, !reduced, fresh > 0, age < 1.4 else { return output }
    var end = output.endIndex
    for i in 0..<fresh {
      let chars = output.characters
      let space = chars[..<end].lastIndex(where: { $0.isWhitespace })
      let start = space.map { chars.index(after: $0) } ?? output.startIndex
      guard start < end else { break }
      let t = max(0, age - 0.085 * Double(fresh - 1 - i))
      let white = min(1, max(0, (t - 0.29) / 0.65))
      output[start..<end].foregroundColor = Color(
        red: 0.51 + 0.49 * white, green: 0.74 + 0.26 * white, blue: 1,
        opacity: solid ? 1 : min(1, 0.24 + t * 4.0))
      guard start > output.startIndex else { break }
      end = output.characters.index(before: start)
    }
    return output
  }
}
