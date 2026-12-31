import ParallaxLogic
import SwiftUI

struct DiscoveryGallery: View {
  let photos: [AnswerMedia]
  let credits: [DiscoveryDetails.Reference]
  let source: String?
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Binding var current: URL?
  let identifier: String
  var showExpand = false
  var fit = false
  private struct Selection: Identifiable {
    let art: AnswerMedia
    let image: UIImage
    var id: URL { art.url }
  }
  @State private var selected: Selection?

  var body: some View {
    Group {
      if photos.count == 1, let item = photos.first {
        Color.clear.aspectRatio(1.56, contentMode: .fit).overlay { card(item) }
      } else {
        GeometryReader { frame in
          let inset = max(32, frame.size.width * 0.095)
          let sideScale: CGFloat = reduce ? 1 : 0.91
          ScrollView(.horizontal) {
            HStack(spacing: Measure.gap) {
              ForEach(photos) { item in
                card(item)
                  .frame(width: frame.size.width - inset * 2, height: frame.size.height)
                  .scrollTransition(.interactive, axis: .horizontal) { view, phase in
                    view.scaleEffect(phase.isIdentity ? 1 : sideScale)
                      .opacity(phase.isIdentity ? 1 : 0.52)
                  }.id(item.url)
              }
            }.scrollTargetLayout()
          }
          .contentMargins(.horizontal, inset, for: .scrollContent)
          .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
          .scrollPosition(id: $current, anchor: .center)
          .scrollIndicators(.hidden)
          .accessibilityIdentifier(identifier)
        }
        .aspectRatio(1.82, contentMode: .fit)
        .padding(.horizontal, -Measure.gutter)
      }
    }
    .fullScreenCover(item: $selected) { selection in
      ArtworkViewer(image: selection.image, caption: selection.art.caption,
        credit: credits.first(where: { $0.url == selection.art.url.absoluteString })?.source ?? source)
    }
  }

  private func card(_ item: AnswerMedia) -> some View {
    WebPhoto(item: item, compact: !showExpand, open: { image in
      selected = Selection(art: item, image: image)
    }, uncropped: fit)
    .background(Ink.underlay)
    .clipShape(.rect(cornerRadius: Measure.artRadius))
    .accessibilityValue("Photo \((photos.firstIndex(of: item) ?? 0) + 1) of \(photos.count)")
  }
}
