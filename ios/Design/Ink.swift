import ParallaxLogic
import SwiftUI

extension InkRole {
  var color: Color {
    Color(
      .sRGB, red: Double(rawValue >> 16 & 255) / 255,
      green: Double(rawValue >> 8 & 255) / 255, blue: Double(rawValue & 255) / 255)
  }
}

enum Ink {
  static let canvas = InkRole.canvas.color
  static let reading = InkRole.reading.color
  static let surface = InkRole.card.color
  static let message = InkRole.message.color
  static let primary = InkRole.text.color
  static let secondary = InkRole.secondary.color
  static let accent = InkRole.accent.color
  static let border = Color.white.opacity(0.085)
  static let review = InkRole.amber.color
  static let warning = InkRole.warning.color
  static let success = InkRole.success.color
  static let danger = InkRole.danger.color
  static let placeholder = InkRole.placeholder.color
  static let control = InkRole.control.color
  static let outline = InkRole.outline.color
  static let quietControl = Color.white.opacity(0.08)
  static let selectedTab = Color.white.opacity(0.29)
  static let raised = InkRole.raised.color
  static let underlay = InkRole.underlay.color
  static let drawer = InkRole.drawer.color
  static let passage = InkRole.passage.color
  enum Data {
    static let strength = InkRole.violet.color
    static let yoga = InkRole.amber.color
    static let sleep = InkRole.violet.color
    static let walking = InkRole.sage.color
    static let water = InkRole.water.color
    static let cycling = InkRole.rose.color
    static let plans = InkRole.amber.color
    static let decider = InkRole.amber.color
    static let studio = InkRole.accent.color
    static let hosted = InkRole.water.color
    static let web = InkRole.sage.color
  }
  enum Figure {
    static let gold = InkRole.amber.color
    static let blue = InkRole.water.color
    static let teal = InkRole.accent.color
    static let rose = InkRole.rose.color
    static let muted = InkRole.figureMuted.color
    static let ink = InkRole.figureInk.color
    static let moon = InkRole.figureMoon.color
    static let shadow = InkRole.figureShadow.color
    static let night = InkRole.figureNight.color
    static let highlight = InkRole.figureHighlight.color
    static let falloff = InkRole.figureFalloff.color
  }
}

enum TypeStyle {
  static let title = Font.title3.weight(.medium)
  static let headline = Font.headline
  static let readingTitle = Font.system(.title, design: .serif, weight: .medium)
  static let readingRow = Font.system(.title3, design: .serif, weight: .medium)
  static let label = Font.body.weight(.medium)
  static let cardTitle = Font.callout.weight(.medium)
  static let body = Font.body
  static let detail = Font.subheadline
  static let caption = Font.footnote
  static let filter = Font.subheadline.weight(.medium)
  static let value = Font.title.monospacedDigit()
}
enum Measure {
  static let tight: CGFloat = 4
  static let gap: CGFloat = 8
  static let inset: CGFloat = 12
  static let content: CGFloat = 16
  static let gutter: CGFloat = 20
  static let hit: CGFloat = 44
  static let cardRadius: CGFloat = 23
  static let artSize: CGFloat = 46
  static let artRadius: CGFloat = 12
  static let glyph: CGFloat = 19
  static let rule: CGFloat = 0.7
}
