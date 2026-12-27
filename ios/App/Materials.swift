import SwiftUI
import UIKit

enum Rhythm {
  static func change(_ reduce: Bool) -> Animation {
    reduce ? .linear(duration: 0.12) : .smooth(duration: 0.28)
  }
  static func unfold(_ reduce: Bool) -> Animation {
    reduce ? .linear(duration: 0.14) : .smooth(duration: 0.52)
  }
  static func layer(_ reduce: Bool) -> Animation {
    reduce ? .linear(duration: 0.13) : .smooth(duration: 0.39)
  }
  static func slide(_ reduce: Bool) -> AnyTransition {
    reduce ? .opacity : .move(edge: .leading).combined(with: .opacity)
  }
}

extension View {
  func glyph(_ size: CGFloat = 18, weight: Font.Weight = .medium) -> some View {
    font(.system(size: size, weight: weight, design: .rounded)).symbolRenderingMode(.monochrome)
  }
  func glass(_ radius: CGFloat = 23, rest: Bool = false) -> some View {
    modifier(ControlGlass(radius: radius, rest: rest))
  }
  func aboveDock() -> some View {
    padding(.bottom, Dock.height)
      .background(alignment: .bottom) {
        EdgeMist(dock: true).frame(height: Dock.height + 111)
          .padding(.bottom, -36).allowsHitTesting(false)
      }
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
  @Environment(\.accessibilityReduceTransparency) private var solid
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if solid {
      content.background(Color(0x1e1e20), in: shape)
        .overlay(shape.stroke(Ink.border, lineWidth: 0.8).allowsHitTesting(false))
    } else {
      // Keep the field mounted while its size and tint change. Replacing it loses the first tap.
      let edge = rest ? Color(0x161617).opacity(0.17) : Color.white.opacity(0.052)
      let centre = rest ? Color(0x1f1f1f).opacity(0.55) : Color.white.opacity(0.052)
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
  @Environment(\.accessibilityReduceTransparency) var solid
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
