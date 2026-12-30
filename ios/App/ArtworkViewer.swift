import ParallaxLogic
import SwiftUI

struct ArtworkViewer: View {
  let image: UIImage
  let caption: String
  let credit: String?
  @Environment(\.dismiss) private var dismiss
  @State private var zoom: CGFloat = 1
  @GestureState private var pinch: CGFloat = 1

  var body: some View {
    NavigationStack {
      VStack(spacing: Measure.inset) {
        GeometryReader { frame in
          let scale = min(5, max(1, zoom * pinch))
          let fit = min(frame.size.width / image.size.width, frame.size.height / image.size.height)
          ScrollView([.horizontal, .vertical]) {
            Image(uiImage: image).resizable()
              .frame(width: image.size.width * fit * scale, height: image.size.height * fit * scale)
              .accessibilityLabel(caption).accessibilityIdentifier("Full photo")
          }.defaultScrollAnchor(.center).scrollIndicators(.hidden)
            .simultaneousGesture(MagnifyGesture()
              .updating($pinch) { value, state, _ in state = value.magnification }
              .onEnded { zoom = min(5, max(1, zoom * $0.magnification)) })
            .onTapGesture(count: 2) { zoom = zoom > 1 ? 1 : 2 }
        }
        if let credit, let url = URL(string: credit), AnswerMedia.canEmbed(url) {
          Link(caption, destination: url).font(TypeStyle.detail).padding(.horizontal)
            .multilineTextAlignment(.center).frame(minHeight: Measure.hit)
        }
      }.toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close viewer", systemImage: "xmark") { dismiss() }
        }
        ToolbarItem(placement: .primaryAction) {
          Button(zoom > 1 ? "Fit image" : "Zoom in",
            systemImage: zoom > 1 ? "minus.magnifyingglass" : "plus.magnifyingglass") {
            zoom = zoom > 1 ? 1 : 2
          }
        }
      }
    }
  }
}
