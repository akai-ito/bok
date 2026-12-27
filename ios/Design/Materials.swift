import ParallaxLogic
import SwiftUI
import UIKit

extension EnvironmentValues {
  @Entry var previewReducedMotion = false
  @Entry var previewSolid = false
  var reducedMotion: Bool { accessibilityReduceMotion || previewReducedMotion }
  var solidControls: Bool { accessibilityReduceTransparency || previewSolid }
}

enum Rhythm {
  private static func movement(_ role: Timing, _ reduce: Bool) -> Animation {
    let duration = role.seconds(reduceMotion: reduce)
    return reduce ? .linear(duration: duration) : .smooth(duration: duration)
  }
  static func change(_ reduce: Bool) -> Animation { movement(.change, reduce) }
  static func unfold(_ reduce: Bool) -> Animation { movement(.unfold, reduce) }
  static func layer(_ reduce: Bool) -> Animation { movement(.layer, reduce) }
  static func tap(_ reduce: Bool) -> Animation? { reduce ? nil : movement(.tap, false) }
  static let arrival = Animation.easeOut(duration: Timing.typing.seconds(reduceMotion: false))
  static let line = Animation.easeOut(duration: Timing.line.seconds(reduceMotion: false))
  static let shimmer = Animation.linear(duration: 1.48).repeatForever(autoreverses: false)
  static func lift(_ reduce: Bool) -> AnyTransition {
    reduce ? .opacity : .offset(y: 14).combined(with: .opacity)
  }
  static func slide(_ reduce: Bool) -> AnyTransition {
    reduce ? .opacity : .move(edge: .leading).combined(with: .opacity)
  }
}

enum Feedback {
  // A crisp stop for moving between choices. A heavier impact marks a commitment.
  static let selection = SensoryFeedback.impact(flexibility: .rigid, intensity: 0.9)
  static let check = SensoryFeedback.impact(weight: .medium, intensity: 1)
  static let release = SensoryFeedback.impact(flexibility: .rigid, intensity: 1)
  static let layer = SensoryFeedback.impact(weight: .medium, intensity: 0.85)
  static let send = SensoryFeedback.impact(weight: .heavy, intensity: 0.90)
  static let record = SensoryFeedback.impact(weight: .medium, intensity: 1)
  static let confirm = SensoryFeedback.success
}

extension View {
  func glyph(_ size: CGFloat = 18, weight: Font.Weight = .medium) -> some View {
    font(.system(size: size, weight: weight, design: .rounded)).symbolRenderingMode(.monochrome)
  }
  func glass(_ radius: CGFloat = 23, rest: Bool = false) -> some View {
    modifier(ControlGlass(radius: radius, rest: rest))
  }
  func controlBackdrop(top: Bool = false) -> some View {
    background {
      EdgeMist(top: top).padding(top ? .bottom : .top, -28)
        .ignoresSafeArea(edges: top ? .top : .bottom)
        .allowsHitTesting(false)
    }
  }
}

private struct ControlGlass: ViewModifier {
  let radius: CGFloat
  let rest: Bool
  @Environment(\.solidControls) private var solid
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if solid {
      content.background(InkRole.glassSolid.color, in: shape)
        .overlay(shape.stroke(Ink.border, lineWidth: 0.8).allowsHitTesting(false))
    } else {
      // Keep the field mounted while its size and tint change. Replacing it loses the first tap.
      let edge = rest ? InkRole.glassEdge.color.opacity(0.17) : Color.white.opacity(0.052)
      let centre = rest ? InkRole.glassCentre.color.opacity(0.55) : Color.white.opacity(0.052)
      content.background {
        shape.fill(
          LinearGradient(
            colors: [edge, centre, centre, edge], startPoint: .leading, endPoint: .trailing))
      }.glassEffect(
        (rest ? Glass.clear : Glass.regular).tint(.black.opacity(rest ? 0.22 : 0.32)), in: shape)
    }
  }
}
struct EdgeMist: View {
  var top = false
  var dock = false
  @Environment(\.solidControls) var solid
  var body: some View {
    ZStack {
      if solid {
        Color.black
      } else {
        if dock {
          Rectangle().fill(.ultraThinMaterial)
          LinearGradient(
            colors: [.black.opacity(0.26), .black.opacity(0.53), .black.opacity(0.84)],
            startPoint: .top, endPoint: .bottom)
        } else {
          if top {
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(
              colors: [.black.opacity(0.97), .black.opacity(0.77), .black.opacity(0.48)],
              startPoint: .top, endPoint: .bottom)
          } else {
            Color.black.opacity(0.42)
          }
        }
      }
    }.mask(
      LinearGradient(
        stops: [
          .init(color: .clear, location: 0),
          .init(color: .black.opacity(dock ? 0.42 : 0.27), location: 0.22),
          .init(color: .black, location: dock ? 0.49 : 0.55),
          .init(color: .black.opacity(top || dock ? 1 : 0.04), location: 1),
        ], startPoint: top ? .bottom : .top, endPoint: top ? .top : .bottom))
  }

}
