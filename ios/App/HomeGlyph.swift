import SwiftUI

struct HomeGlyph: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      .init(x: rect.minX + x * rect.width / 24, y: rect.minY + y * rect.height / 24)
    }
    path.move(to: point(12, 1.3))
    path.addCurve(to: point(20.8, 6.2), control1: point(14.1, 1.3), control2: point(17.8, 4.2))
    path.addCurve(to: point(22.8, 10.8), control1: point(22.4, 7.4), control2: point(22.8, 8.8))
    path.addLine(to: point(22.8, 17.9))
    path.addCurve(to: point(18.2, 22.4), control1: point(22.8, 21.2), control2: point(21.4, 22.4))
    path.addLine(to: point(16.6, 22.4))
    path.addQuadCurve(to: point(15.1, 20.9), control: point(15.1, 22.4))
    path.addLine(to: point(15.1, 18))
    path.addCurve(to: point(8.9, 18), control1: point(15.1, 13.8), control2: point(8.9, 13.8))
    path.addLine(to: point(8.9, 20.9))
    path.addQuadCurve(to: point(7.4, 22.4), control: point(8.9, 22.4))
    path.addLine(to: point(5.8, 22.4))
    path.addCurve(to: point(1.2, 17.9), control1: point(2.6, 22.4), control2: point(1.2, 21.2))
    path.addLine(to: point(1.2, 10.8))
    path.addCurve(to: point(3.2, 6.2), control1: point(1.2, 8.8), control2: point(1.6, 7.4))
    path.addCurve(to: point(12, 1.3), control1: point(6.2, 4.2), control2: point(9.9, 1.3))
    path.closeSubpath()
    return path
  }
}
