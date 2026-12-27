import SwiftUI

// Only bundled, reviewed documents for this experiment. No executable code or system actions.
// The catalogue is deliberately small. This is a design test, not an A2UI implementation.
private indirect enum NumberRule: Decodable, Sendable {
  case number(Double)
  case name(String)
  case operation(String, [NumberRule])
  init(from d: Decoder) throws {
    let v = try d.singleValueContainer()
    if let n = try? v.decode(Double.self) {
      self = .number(n)
      return
    }
    if let key = try? v.decode(String.self) {
      self = .name(key)
      return
    }
    var a = try d.unkeyedContainer()
    let op = try a.decode(String.self)
    let arity = ["sin", "cos", "abs", "floor"].contains(op) ? 1 : 2
    var args: [NumberRule] = []
    for _ in 0..<arity { args.append(try a.decode(NumberRule.self)) }
    guard a.isAtEnd,
      ["+", "-", "*", "/", "min", "max", "%", "sin", "cos", "abs", "floor"].contains(op)
    else {
      throw DecodingError.dataCorruptedError(in: a, debugDescription: "Unknown calculation")
    }
    self = .operation(op, args)
  }
  func value(_ i: Int, _ fields: [String: Double]) -> Double {
    switch self {
    case .number(let n): return n
    case .name(let n): return n == "i" ? Double(i) : fields[n] ?? .nan
    case .operation(let op, let args):
      let a = args[0].value(i, fields)
      let b = args.count > 1 ? args[1].value(i, fields) : 0
      switch op {
      case "+": return a + b
      case "-": return a - b
      case "*": return a * b
      case "/": return a / b
      case "%": return a.truncatingRemainder(dividingBy: b)
      case "min": return min(a, b)
      case "max": return max(a, b)
      case "sin": return sin(a)
      case "cos": return cos(a)
      case "abs": return abs(a)
      case "floor": return floor(a)
      default: return .nan
      }
    }
  }
}
private struct AnswerDocument: Decodable, Sendable {
  let title: String, lead: String, blocks: [Block]
  struct Block: Decodable, Sendable {
    enum Kind: String, Decodable { case scene, slider, choice, text }
    let kind: Kind
    let height: Double?, marks: [Mark]?, id: String?, label: String?, options: [String]?,
      text: String?
    let min: Double?, max: Double?, initial: Double?, step: Double?
  }
  struct Mark: Decodable, Sendable {
    enum Shape: String, Decodable { case circle, line, rect, label }
    enum Tone: String, Decodable { case white, muted, blue, teal, gold, ink, rose }
    enum CodingKeys: String, CodingKey {
      case shape, color, x, y, w, h, opacity, text
      case copies = "repeat"
    }
    let shape: Shape, color: Tone
    let x: NumberRule, y: NumberRule, w: NumberRule?, h: NumberRule?, opacity: NumberRule?
    let copies: Int?, text: String?
    @MainActor var pigment: Color {
      switch color {
      case .white: .white
      case .muted: Ink.Figure.muted
      case .blue: Ink.Figure.blue
      case .teal: Ink.Figure.teal
      case .gold: Ink.Figure.gold
      case .ink: Ink.Figure.ink
      case .rose: Ink.Figure.rose
      }
    }
  }
  @concurrent static func load(_ resource: String) async throws -> AnswerDocument {
    guard let file = Bundle.main.url(forResource: resource, withExtension: "json") else {
      throw CocoaError(.fileReadNoSuchFile)
    }
    let data = try Data(contentsOf: file)
    guard data.count < 32000 else { throw CocoaError(.fileReadTooLarge) }
    let d = try JSONDecoder().decode(Self.self, from: data)
    guard (1...5).contains(d.blocks.count) else { throw CocoaError(.fileReadCorruptFile) }
    for b in d.blocks {
      switch b.kind {
      case .scene:
        guard (1...260).contains(b.height ?? 0), let marks = b.marks, marks.count <= 96,
          marks.allSatisfy({ (1...48).contains($0.copies ?? 1) })
        else { throw CocoaError(.fileReadCorruptFile) }
      case .slider:
        guard let lo = b.min, let hi = b.max, let s = b.step, hi > lo, s > 0, b.id != nil,
          let v = b.initial, (lo...hi).contains(v)
        else { throw CocoaError(.fileReadCorruptFile) }
      case .choice:
        guard b.id != nil, (1...6).contains(b.options?.count ?? 0) else {
          throw CocoaError(.fileReadCorruptFile)
        }
      case .text:
        guard b.text != nil else { throw CocoaError(.fileReadCorruptFile) }
      }
    }
    return d
  }
}
private struct LiveIllustration: View {
  let block: AnswerDocument.Block
  let fields: [String: Double]
  var body: some View {
    Canvas { context, size in
      let unit = size.width / 320
      context.scaleBy(x: unit, y: unit)
      for mark in block.marks ?? [] {
        for i in 0..<(mark.copies ?? 1) {
          let x = mark.x.value(i, fields)
          let y = mark.y.value(i, fields)
          let w = mark.w?.value(i, fields) ?? 0
          let h = mark.h?.value(i, fields) ?? 0
          let alpha = mark.opacity?.value(i, fields) ?? 1
          guard [x, y, w, h, alpha].allSatisfy({ $0.isFinite && abs($0) < 10000 }) else { continue }
          let shade = GraphicsContext.Shading.color(mark.pigment)
          context.opacity = min(max(0, alpha), 1)
          switch mark.shape {
          case .rect: context.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: shade)
          case .circle:
            context.fill(
              Path(ellipseIn: CGRect(x: x - w / 2, y: y - w / 2, width: w, height: w)), with: shade)
          case .line:
            var p = Path()
            p.move(to: .init(x: x, y: y))
            p.addLine(to: .init(x: x + w, y: y + h))
            context.stroke(p, with: shade, lineWidth: 1.5)
          case .label:
            context.draw(
              Text(mark.text ?? "").font(.system(size: 12)).foregroundColor(mark.pigment),
              at: .init(x: x, y: y))
          }
        }
      }
    }.aspectRatio(320 / (block.height ?? 1), contentMode: .fit).background(Ink.canvas).clipped()
  }
}
struct AnswerSurface: View {
  var resource = "AnswerTrial"
  @State private var content: AnswerDocument?
  @State private var values: [String: Double] = [:]
  @State private var invalid = false
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      if let content {
        Text(content.title).font(.title.weight(.medium)).tracking(-0.7)
        Text(content.lead).lineSpacing(4)
        ForEach(content.blocks.indices, id: \.self) { i in
          render(content.blocks[i])
        }
      } else if invalid {
        Text("Couldn’t read the interactive answer.")
      } else {
        ProgressView()
      }
    }.task(id: resource) {
      do {
        let d = try await AnswerDocument.load(resource)
        for b in d.blocks {
          if let id = b.id {
            values[id] = ProcessInfo.processInfo.arguments.contains("-endValue") ? b.max : b.initial
          }
        }
        content = d
      } catch { invalid = true }
    }
  }
  @ViewBuilder private func render(_ b: AnswerDocument.Block) -> some View {
    switch b.kind {
    case .scene:
      LiveIllustration(block: b, fields: values)
        .accessibilityElement(children: .ignore).accessibilityLabel(b.text ?? "")
        .accessibilityAddTraits(.isImage)
    case .text: Text(b.text ?? "").foregroundStyle(Ink.secondary).lineSpacing(4)
    case .slider:
      if let id = b.id, let lo = b.min, let hi = b.max, let step = b.step {
        VStack(alignment: .leading, spacing: 4) {
          Text(b.label ?? "").font(.subheadline.weight(.medium))
          Slider(
            value: Binding(get: { values[id] ?? lo }, set: { values[id] = $0 }), in: lo...hi,
            step: step
          )
          .tint(.white).accessibilityLabel(b.label ?? id)
        }.padding(.horizontal, 16).padding(.vertical, 14).tile()
      }
    case .choice:
      if let id = b.id, let options = b.options {
        Picker(
          b.label ?? "",
          selection: Binding(get: { Int(values[id] ?? 0) }, set: { values[id] = Double($0) })
        ) {
          ForEach(options.indices, id: \.self) { i in Text(options[i]).tag(i) }
        }.pickerStyle(.segmented)
      }
    }
  }
}
