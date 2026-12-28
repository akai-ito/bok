import SwiftUI
import UIKit

/// SwiftUI's static text menu on iPhone copies the whole paragraph. Use
/// TextKit for word selection and handles, with the enclosing reader scrolling.
struct SelectablePassage: UIViewRepresentable {
  let text: AttributedString
  let style: UIFont.TextStyle
  let color: Color
  let spacing: CGFloat
  let bold: Bool
  let monospaced: Bool
  var onTap: (() -> Void)?
  @Environment(\.openURL) private var openURL
  @Environment(\.dynamicTypeSize) private var typeSize

  init(
    _ text: AttributedString, style: UIFont.TextStyle = .body, color: Color = Ink.passage,
    spacing: CGFloat = 4, bold: Bool = false, monospaced: Bool = false,
    onTap: (() -> Void)? = nil
  ) {
    self.text = text
    self.style = style
    self.color = color
    self.spacing = spacing
    self.bold = bold
    self.monospaced = monospaced
    self.onTap = onTap
  }

  @MainActor final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
    var tap: UITapGestureRecognizer?

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      guard let view = gestureRecognizer.view as? UITextView else { return false }
      return view.selectedRange.length == 0
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }

    @objc func tapped(_ gesture: UITapGestureRecognizer) {
      guard let view = gesture.view as? UITextView, view.selectedRange.length == 0 else { return }
      last?.onTap?()
    }

    var open: OpenURLAction?
    var last: SelectablePassage?
    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.open?(url) }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.backgroundColor = .clear
    view.isEditable = false
    view.isSelectable = true
    view.isScrollEnabled = false
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.textDragInteraction?.isEnabled = false
    view.tintColor = UIColor(Ink.Data.water)
    view.linkTextAttributes = [.foregroundColor: UIColor(Ink.Data.water), .underlineStyle: NSUnderlineStyle.single.rawValue]
    view.delegate = context.coordinator
    return view
  }

  func updateUIView(_ view: UITextView, context: Context) {
    context.coordinator.open = openURL
    // The text view handles its own touches, so the bubble alone cannot see a tap on a word.
    if onTap != nil, context.coordinator.tap == nil {
      let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped))
      tap.delegate = context.coordinator
      tap.cancelsTouchesInView = false
      view.addGestureRecognizer(tap)
      context.coordinator.tap = tap
    }
    context.coordinator.tap?.isEnabled = onTap != nil
    let previous = context.coordinator.last
    context.coordinator.last = self
    if let last = previous, last.text == text, last.style == style,
      last.color == color, last.spacing == spacing, last.bold == bold,
      last.monospaced == monospaced, last.typeSize == typeSize { return }
    let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = spacing
    let result = NSMutableAttributedString()
    for run in text.runs {
      let intent = run.inlinePresentationIntent ?? []
      let caption = run.font == TypeStyle.caption.bold() || run.font == TypeStyle.caption
      let base = UIFont.preferredFont(forTextStyle: caption ? .footnote : style, compatibleWith: traits)
      var font = monospaced || intent.contains(.code)
        ? UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: .regular) : base
      var symbols = font.fontDescriptor.symbolicTraits
      if bold || intent.contains(.stronglyEmphasized) || run.font == TypeStyle.caption.bold() {
        symbols.insert(.traitBold)
      }
      if intent.contains(.emphasized) { symbols.insert(.traitItalic) }
      if let face = font.fontDescriptor.withSymbolicTraits(symbols) {
        font = UIFont(descriptor: face, size: font.pointSize)
      }
      var attributes: [NSAttributedString.Key: Any] = [
        .font: font, .paragraphStyle: paragraph, .foregroundColor: UIColor(color),
      ]
      if let link = run.link { attributes[.link] = link }
      if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      result.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
    }
    // Publishing another progress event must not reset the selected range.
    if !view.attributedText.isEqual(to: result) { view.attributedText = result }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
    let ideal = ceil(uiView.attributedText.size().width)
    let width = min(proposal.width ?? ideal, ideal)
    guard width > 0 else { return .zero }
    let size = uiView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
    return CGSize(width: width, height: ceil(size.height))
  }
}
