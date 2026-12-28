/// Display sRGB values. Use roles rather than a screen-specific palette.
/// No app, user data or UI framework is needed to check a combination.
public enum InkRole: Int, CaseIterable, Sendable {
  case canvas = 0x000000
  case reading = 0x141416
  case card = 0x1c1c1c
  case message = 0x242424
  case underlay = 0x161616
  case raised = 0x323232
  case drawer = 0x202021
  case glassEdge = 0x161617
  case glassCentre = 0x1f1f1f
  case glassSolid = 0x1e1e20
  case text = 0xf6f5f2
  case accent = 0xe4e3df
  case passage = 0xd8d8dc
  case secondary = 0xa4a4aa
  case placeholder = 0xa1a1a6
  case control = 0x99999f
  case outline = 0x787880
  case amber = 0xffca78
  public static let warning = InkRole.amber
  case danger = 0xff938b
  case success = 0xb6d9bc
  case violet = 0xc2b0ee
  case sage = 0xbad1a2
  case water = 0x9bcaca
  case rose = 0xecacbb
  case figureMuted = 0x737782
  case figureInk = 0x0a0b0e
  case figureMoon = 0x917860
  case figureShadow = 0x3c332e
  case figureNight = 0x191819
  case figureHighlight = 0xe8cfac
  case figureFalloff = 0x544035
}

public enum Timing: CaseIterable, Sendable {
  case tap, change, layer, unfold, line, typing
  public func seconds(reduceMotion: Bool) -> Double {
    if reduceMotion { return self == .typing ? 0 : 0.12 }
    return switch self {
    case .tap: 0.20
    case .change: 0.28
    case .layer: 0.39
    case .unfold: 0.52
    case .line: 0.13
    case .typing: 0.20
    }
  }
}
