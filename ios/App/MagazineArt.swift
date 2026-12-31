import MapKit
import ParallaxLogic
import SwiftUI
import Vision

/// Sized by the story before loading. Only visible frames start image requests.
struct MagazineArt: View {
  let pictures: [AnswerMedia]
  let format: MagazineStory.Format
  let subject: String
  let preview: VenuePreview?
  var protect = false
  var route: [[Double]] = []
  @State private var visible = false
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

  @MainActor private static let cache: NSCache<NSURL, UIImage> = {
    let cache = NSCache<NSURL, UIImage>()
    cache.totalCostLimit = 48 * 1024 * 1024
    return cache
  }()

  static func clear() { cache.removeAllObjects() }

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
      .onScrollVisibilityChange(threshold: 0.01) { value in
        visible = value
        if !value { tiles = [] }
      }
      .task(id: visible) {
        guard visible else { return }
        finished = false
        var choices = Array(pictures.prefix(multiple ? 4 : 1))
        if choices.isEmpty, let preview, let photo = try? await PhotoRequest.preview(preview) {
          choices = [photo]
        }
        guard !Task.isCancelled else { return }
        let pool = choices
        captions = pool.map(\.caption)
        let compare = multiple
        let frame = format == .cover ? 0.71 : 1.02
        await withTaskGroup(of: Tile?.self) { group in
          for (index, picture) in pool.enumerated() {
            let existing = Self.cache.object(forKey: picture.url as NSURL)
            group.addTask {
              let image: UIImage
              if let existing { image = existing }
              else if let loaded = try? await PhotoRequest.load(picture.url) { image = loaded }
              else { return nil }
              guard !Task.isCancelled else { return nil }
              return Self.analyse(image, index: index, compare: compare)
            }
          }
          var found = [Tile]()
          for await result in group {
            guard !Task.isCancelled, let result else { continue }
            let image = result.image
            Self.cache.setObject(image, forKey: pool[result.index].url as NSURL,
              cost: Int(image.size.width * image.size.height * 4))
            found.append(result)
            if tiles.isEmpty { tiles = [result] }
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
  }

  private nonisolated static func analyse(_ image: UIImage, index: Int, compare: Bool) -> Tile {
    var observation: VNImageAestheticsScoresObservation?
    if compare, let bitmap = image.cgImage {
      let request = VNCalculateImageAestheticsScoresRequest()
      try? VNImageRequestHandler(cgImage: bitmap).perform([request])
      observation = request.results?.first
    }
    return Tile(index: index, image: image, quality: observation?.overallScore ?? 0,
      utility: observation?.isUtility ?? false)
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
