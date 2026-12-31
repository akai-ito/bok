import MapKit
import ParallaxLogic
import SwiftUI

/// Stable frames load just ahead of the scroll, keeping a short return path warm.
struct MagazineArt: View {
  let pictures: [AnswerMedia]
  let format: MagazineStory.Format
  let subject: String
  let preview: VenuePreview?
  var protect = false
  var route: [[Double]] = []
  @State private var visible = false
  @State private var nearby = false
  @State private var tiles: [Tile] = []
  @State private var finished = false
  @State private var captions: [String] = []

  private struct Tile: Sendable {
    let index: Int
    let image: UIImage
    let quality: Float
    let utility: Bool
    var ratio: Double { image.size.width / image.size.height }

    func score(_ frame: Double) -> Double {
      MagazinePhoto.score(quality: quality, utility: utility, aspect: ratio, frame: frame)
    }
  }

  private var pixels: Int {
    switch format {
    case .cover: 1080
    case .collection: multiple ? 720 : 1080
    case .pair, .portrait: 640
    case .brief, .editorial: 360
    }
  }

  private var multiple: Bool {
    !protect && (format == .cover || format == .collection) && pictures.count > 1
  }

  var body: some View {
    Rectangle().fill(Ink.underlay)
      .overlay {
        if let first = tiles.first {
          if tiles.count > 1 {
            GeometryReader { geometry in
              HStack(spacing: 3) {
                tile(first).frame(width: geometry.size.width * (tiles.count == 3 ? 0.64 : 0.54))
                VStack(spacing: 3) {
                  tile(tiles[1])
                  if tiles.count == 3 { tile(tiles[2]) }
                }
              }
            }
          } else {
            tile(first)
          }
        } else if finished {
          Text(verbatim: subject).font(TypeStyle.readingRow)
            .foregroundStyle(Ink.secondary).lineLimit(3).padding(8)
        } else if visible {
          ProgressView().controlSize(.small)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if visible, route.count > 2 {
          RouteInset(path: route).frame(width: 116, height: 92)
            .clipShape(.rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.6), lineWidth: 1))
            .padding(10).allowsHitTesting(false)
        }
      }
      .clipShape(.rect(cornerRadius: format == .brief ? 12 : 18))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(tiles.first.flatMap { captions.indices.contains($0.index) ? captions[$0.index] : nil } ?? subject))
      .accessibilityIdentifier(tiles.isEmpty ? "Magazine artwork pending" : "Magazine artwork")
      .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
      .onGeometryChange(for: Bool.self) { geometry in
        guard let viewport = geometry.bounds(of: .scrollView) else { return false }
        // Bounds are expressed in the artwork's local coordinates.
        return viewport.maxY >= -min(500, viewport.height * 0.7)
          && viewport.minY <= geometry.size.height + 240
      } action: { nearby = $0 }
      .task(id: visible || nearby) {
        guard visible || nearby else {
          if !tiles.isEmpty {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { tiles = []; finished = false }
          }
          return
        }
        guard !finished || tiles.isEmpty else { return }
        if !visible {
          try? await Task.sleep(for: .milliseconds(120))
          guard !Task.isCancelled else { return }
        }
        await load()
      }
  }

  private func load() async {
    finished = false
    var choices = Array(pictures.prefix(multiple ? 4 : 1))
    if choices.isEmpty, let preview, let photo = try? await PhotoRequest.preview(preview) {
      choices = [photo]
    }
    guard !Task.isCancelled else { return }
    captions = choices.map(\.caption)
    let compare = multiple
    let frame = format == .cover ? 0.71 : 1.02
    let target = pixels
    await withTaskGroup(of: Tile?.self) { group in
      for (index, picture) in choices.enumerated() {
        group.addTask {
          guard let result = try? await PhotoRequest.discoveryArtwork.frame(
            picture.url, pixels: target, compare: compare), !Task.isCancelled else { return nil }
          return Tile(index: index, image: UIImage(cgImage: result.image),
            quality: result.rating?.quality ?? 0, utility: result.rating?.utility ?? false)
        }
      }
      var found = [Tile]()
      var interim: Task<Void, Never>?
      defer { interim?.cancel() }
      for await result in group {
        guard !Task.isCancelled, let result else { continue }
        found.append(result)
        // A slow companion photo should not delay the whole cover. Cached
        // collections arrive together without flashing an arbitrary first tile.
        if found.count == 1 && compare && tiles.isEmpty {
          interim = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            if !Task.isCancelled && tiles.isEmpty { tiles = [result] }
          }
        }
      }
      guard !Task.isCancelled else { return }
      found.sort {
        let left = $0.score(frame), right = $1.score(frame)
        return left == right ? $0.index < $1.index : left > right
      }
      tiles = Array(found.prefix(3))
      finished = true
    }
  }

  private func tile(_ tile: Tile) -> some View {
    Color.clear.overlay {
      GeometryReader { bounds in
        let ratio = max(bounds.size.width, 1) / max(bounds.size.height, 1)
        let fit = protect || min(tile.ratio / ratio, ratio / tile.ratio) < (format == .pair ? 0.72 : 0.60)
        let photo = Image(uiImage: tile.image).resizable()
        ZStack {
          if fit {
            photo.scaledToFill().frame(width: bounds.size.width, height: bounds.size.height)
              .blur(radius: 24).opacity(0.34)
          }
          photo.aspectRatio(contentMode: fit ? .fit : .fill)
            .frame(width: bounds.size.width, height: bounds.size.height)
        }.clipped()
      }
    }.clipped()
  }
}

private struct RouteInset: View {
  let path: [[Double]]
  var body: some View {
    let coordinates = path.map { CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) }
    Map(interactionModes: []) {
      MapPolyline(coordinates: coordinates).stroke(.black, lineWidth: 4)
      MapPolyline(coordinates: coordinates).stroke(Ink.Data.walking, lineWidth: 2)
    }.mapStyle(.standard(pointsOfInterest: .excludingAll))
  }
}
