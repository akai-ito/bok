import MapKit
import SwiftUI

/// Shared by authored screens and generated answers. All sizes and colours belong to Bok.
struct MeasureReadout: View {
  let label: String
  let amount: String
  var ink = Ink.primary
  var body: some View {
    VStack(alignment: .leading, spacing: Measure.tight) {
      Text(label).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
      Text(amount).font(TypeStyle.value).foregroundStyle(ink).contentTransition(.numericText())
    }.frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
  }
}

struct FlowingRow: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    flow(proposal.width ?? 320, subviews, nil)
  }
  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    _ = flow(bounds.width, subviews, bounds.origin)
  }
  private func flow(_ width: CGFloat, _ views: Subviews, _ origin: CGPoint?) -> CGSize {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var height: CGFloat = 0
    let w = width.isFinite ? max(0, width) : 320
    for item in views {
      let proposal = ProposedViewSize(
        width: min(w, item.sizeThatFits(.unspecified).width), height: nil)
      let size = item.sizeThatFits(proposal)
      if x > 0 && x + size.width > w {
        x = 0
        y += height + Measure.gap
        height = 0
      }
      if let origin {
        item.place(at: CGPoint(x: origin.x + x, y: origin.y + y), proposal: proposal)
      }
      x += size.width + Measure.gap
      height = max(height, size.height)
    }
    return CGSize(width: w, height: y + height)
  }
}

extension AnswerElement {
  @ViewBuilder var extended: some View {
    switch node.tag {
    case "Grid":
      LazyVGrid(
        columns: Array(
          repeating: GridItem(.flexible(minimum: 0), alignment: .topLeading),
          count: node.columns ?? 2), alignment: .leading, spacing: Measure.inset
      ) { children }
    case "Wrap": FlowingRow { children }
    case "Inset":
      VStack(alignment: .leading, spacing: Measure.gap) { children }.padding(
        .leading, Measure.content)
    case "Carousel":
      ScrollView(.horizontal) {
        HStack(alignment: .top, spacing: Measure.inset) {
          ForEach(node.children) { item in
            AnswerElement(node: item, program: program).containerRelativeFrame(.horizontal) {
              length, _ in length * 0.86
            }
          }
        }.scrollTargetLayout()
      }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
    case "Section":
      VStack(alignment: .leading, spacing: Measure.gap) {
        Text(node.text).font(TypeStyle.headline).accessibilityAddTraits(.isHeader)
        children
      }
    case "Heading", "Bullet", "Footnote", "Quote", "Code", "Emphasis", "Badge", "Icon":
      reading
    case "Toggle", "Segment", "Chips", "Stepper", "DateInput", "TimeInput", "Notes", "Rating",
      "Disclosure":
      interaction
    case "Timeline", "Moment", "Callout", "Swatch", "SymbolTile", "Detail", "Numbered", "MapPin":
      details
    default: dataView
    }
  }

  @ViewBuilder private var reading: some View {
    switch node.tag {
    case "Icon":
      Image(systemName: node.symbol ?? "circle").foregroundStyle(node.color).accessibilityLabel(
        node.text)
    case "Heading": Text(node.text).font(TypeStyle.headline).accessibilityAddTraits(.isHeader)
    case "Quote":
      Text(node.text).font(.system(.body, design: .serif)).italic().padding(.leading, 14)
        .overlay(alignment: .leading) { Capsule().fill(Ink.outline).frame(width: 2) }
    case "Code":
      Text(verbatim: node.text).font(.system(.footnote, design: .monospaced)).textSelection(
        .enabled
      ).padding(12).tile()
    case "Emphasis": Text(node.text).font(.body.weight(.semibold)).foregroundStyle(node.color)
    case "Badge":
      Text(node.text).font(TypeStyle.caption.weight(.medium)).padding(.horizontal, 10).padding(
        .vertical, 5
      )
      .foregroundStyle(node.color).background(node.color.opacity(0.11), in: Capsule())
    case "Bullet":
      HStack(alignment: .firstTextBaseline) {
        Text("•").foregroundStyle(Ink.secondary)
        Text(node.text)
      }
    default:
      Text(node.text).font(.caption).foregroundStyle(Ink.secondary).fixedSize(
        horizontal: false, vertical: true)
    }
  }

  private var number: Binding<Double> {
    Binding(get: { min(node.max ?? 100, max(node.min ?? 0, node.value ?? 0)) }, set: { apply($0) })
  }
  private var date: Binding<Date> {
    let clock = node.tag == "TimeInput"
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = clock ? "HH:mm" : "yyyy-MM-dd"
    return Binding(
      get: { format.date(from: node.selection ?? "") ?? .now },
      set: { apply(format.string(from: $0)) })
  }
  @ViewBuilder private var interaction: some View {
    switch node.tag {
    case "Toggle":
      Toggle(node.text, isOn: Binding(get: { node.checked ?? false }, set: { apply($0) })).tint(
        Ink.accent)
    case "Segment":
      Picker(node.text, selection: textValue) {
        ForEach(node.options ?? [], id: \.self) { option in Text(option).tag(option) }
      }.pickerStyle(.segmented)
    case "Chips":
      FlowingRow {
        ForEach(node.options ?? [], id: \.self) { option in
          Button {
            apply(option)
          } label: {
            Text(option).font(TypeStyle.detail).padding(.horizontal, 12).padding(.vertical, 8)
              .background(
                option == node.selection ? Ink.selectedTab : Ink.quietControl, in: Capsule()
              )
              .frame(minHeight: Measure.hit)
          }.buttonStyle(.plain).accessibilityAddTraits(option == node.selection ? .isSelected : [])
        }
      }.accessibilityElement(children: .contain).accessibilityLabel(node.text)
    case "Stepper":
      Stepper(
        value: number, in: (node.min ?? 0)...(node.max ?? 100), step: node.step ?? 1,
        label: { Text(node.text + " · " + display) })
    case "Notes":
      TextField(node.text, text: textValue, axis: .vertical).lineLimit(3...8).padding(12).tile()
    case "DateInput", "TimeInput":
      DatePicker(
        node.text, selection: date,
        displayedComponents: node.tag == "DateInput" ? .date : .hourAndMinute)
    case "Rating":
      VStack(alignment: .leading, spacing: 4) {
        Text(node.text).font(TypeStyle.detail)
        HStack(spacing: 0) {
          ForEach(1...5, id: \.self) { star in
            Button {
              apply(Double(star))
            } label: {
              Image(systemName: Double(star) <= (node.value ?? 0) ? "star.fill" : "star")
                .foregroundStyle(Ink.Figure.gold)
                .frame(minWidth: Measure.hit, minHeight: Measure.hit)
            }.buttonStyle(.plain).accessibilityLabel("\(star) of 5").accessibilityAddTraits(
              Double(star) == node.value ? .isSelected : [])
          }
        }
      }
    default:
      DisclosureGroup(node.text, isExpanded: $expanded) {
        VStack(alignment: .leading, spacing: Measure.gap) { children }.padding(.top, 8)
      }
    }
  }

  @ViewBuilder private var details: some View {
    switch node.tag {
    case "Timeline":
      VStack(alignment: .leading, spacing: Measure.content) { children }
        .background(alignment: .leading) {
          Rectangle().fill(Ink.border).frame(width: 1).padding(.leading, 5)
        }
    case "Moment":
      HStack(alignment: .top, spacing: Measure.inset) {
        Circle().fill(node.color).frame(width: 11, height: 11).padding(.top, 4)
        VStack(alignment: .leading, spacing: 4) {
          Text(node.text).font(TypeStyle.label)
          children
        }
      }
    case "Detail": LabeledContent(node.text) { children }
    case "Numbered":
      HStack(alignment: .top) {
        Text(display).font(.callout.monospacedDigit()).foregroundStyle(Ink.secondary)
        VStack(alignment: .leading, spacing: 4) {
          if !node.text.isEmpty { Text(node.text) }
          children
        }
      }
    case "Swatch":
      HStack {
        RoundedRectangle(cornerRadius: 6).fill(node.color).frame(width: 26, height: 26)
        Text(node.text).font(TypeStyle.detail)
      }
    case "SymbolTile":
      PreviewRow(title: node.text, detail: node.children.map(\.text).joined(separator: " ")) {
        Image(systemName: node.symbol ?? "circle").font(.title2).foregroundStyle(node.color)
      }
    case "MapPin":
      let center = CLLocationCoordinate2D(
        latitude: node.latitude ?? 0, longitude: node.longitude ?? 0)
      BokMap(name: node.text, center: center)
    default:
      VStack(alignment: .leading, spacing: Measure.gap) {
        if !node.text.isEmpty { Text(node.text).font(TypeStyle.label).foregroundStyle(node.color) }
        children
      }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(node.color.opacity(0.08), in: .rect(cornerRadius: 16))
    }
  }
}
