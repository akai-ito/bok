import AVKit
import ImageIO
import MapKit
import ParallaxLogic
import SwiftUI
import Vision

extension EnvironmentValues {
  @Entry var useDiscoveryArtwork = false
}

/// Keep the page number visible. Caption and attribution appear in the viewer.
struct MediaPages<Content: View>: View {
  let captions: [String]
  @Binding var index: Int
  var showCaptions = true
  @ViewBuilder let content: (Int) -> Content

  var body: some View {
    if !captions.isEmpty {
      VStack(alignment: .leading, spacing: Measure.gap) {
        Color.clear.aspectRatio(1.53, contentMode: .fit)
          .overlay {
            if captions.count == 1 {
              content(0)
            } else {
              TabView(selection: $index) {
                ForEach(captions.indices, id: \.self) { page in content(page).tag(page) }
              }.tabViewStyle(.page(indexDisplayMode: .never))
            }
          }
          .background(Ink.surface)
          .clipShape(.rect(cornerRadius: Measure.cardRadius))
          .contentShape(.rect(cornerRadius: Measure.cardRadius))
        HStack(alignment: .firstTextBaseline, spacing: Measure.inset) {
          if showCaptions {
            Text(verbatim: captions[min(index, captions.count - 1)])
              .font(TypeStyle.detail).fixedSize(horizontal: false, vertical: true)
          }
          if captions.count > 1 {
            Spacer(minLength: 0)
            Text("\(index + 1) / \(captions.count)").monospacedDigit()
              .font(TypeStyle.caption).fixedSize()
              .accessibilityLabel("Page \(index + 1) of \(captions.count)")
              .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: index = min(index + 1, captions.count - 1)
                case .decrement: index = max(0, index - 1)
                @unknown default: break
                }
              }
          }
        }.foregroundStyle(Ink.secondary).padding(.horizontal, Measure.tight)
      }
    }
  }
}

// Separate anonymous requests from the authenticated Bok connection. Bound both transfer
// size and decoded pixels even when a site links a very large original.
final class PhotoRequest: NSObject, URLSessionDownloadDelegate {
  static let limit = 14 * 1024 * 1024
  private let maximumBytes: Int

  init(maximumBytes: Int = PhotoRequest.limit) {
    self.maximumBytes = maximumBytes
  }

  private static let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = 15
    return URLSession(configuration: config)
  }()

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(request.url.map(AnswerMedia.canEmbed) == true ? request : nil)
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
    totalBytesExpectedToWrite: Int64
  ) {
    if max(totalBytesWritten, totalBytesExpectedToWrite) > maximumBytes { downloadTask.cancel() }
  }
  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {}

  static func preview(_ request: VenuePreview) async throws -> AnswerMedia {
    let maxHTML = 2 * 1024 * 1024
    var page = URLRequest(url: request.page, timeoutInterval: 6)
    page.setValue("bytes=0-262143", forHTTPHeaderField: "Range")
    let (file, response) = try await session.download(
      for: page, delegate: PhotoRequest(maximumBytes: maxHTML))
    defer { try? FileManager.default.removeItem(at: file) }
    guard let response = response as? HTTPURLResponse, [200, 206].contains(response.statusCode),
      response.mimeType == "text/html", let url = response.url,
      let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxHTML,
      let media = request.image(in: try Data(contentsOf: file), from: url)
    else { throw URLError(.cannotParseResponse) }
    return media
  }

  static func restaurantPhotos(_ request: VenuePreview) async throws -> [AnswerMedia] {
    let limit = 4 * 1024 * 1024
    let page = URLRequest(url: request.page, timeoutInterval: 8)
    let (file, response) = try await session.download(
      for: page, delegate: PhotoRequest(maximumBytes: limit))
    defer { try? FileManager.default.removeItem(at: file) }
    guard let response = response as? HTTPURLResponse, response.statusCode == 200,
      response.mimeType == "text/html", response.url?.host == request.page.host,
      let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit
    else { throw URLError(.cannotParseResponse) }
    let data = try Data(contentsOf: file)
    return await Task.detached { request.menuPhotos(in: data) }.value
  }

  static let discoveryArtwork = DiscoveryArtwork(
    directory: URL.cachesDirectory.appendingPathComponent("DiscoveryArtwork-v1", isDirectory: true),
    fetch: { url in
      let (file, response) = try await download(url)
      defer { try? FileManager.default.removeItem(at: file) }
      return .init(bytes: try Data(contentsOf: file),
        cacheControl: response.value(forHTTPHeaderField: "Cache-Control"),
        age: TimeInterval(response.value(forHTTPHeaderField: "Age") ?? "") ?? 0)
    },
    score: { photo in
      let request = VNCalculateImageAestheticsScoresRequest()
      try? VNImageRequestHandler(cgImage: photo).perform([request])
      guard let value = request.results?.first else { return nil }
      return .init(quality: value.overallScore, utility: value.isUtility)
    }
  )

  static func discoveryPhoto(_ url: URL, pixels: Int = 1800) async throws -> UIImage {
    let frame = try await discoveryArtwork.frame(url, pixels: pixels)
    return UIImage(cgImage: frame.image)
  }

  private static func download(_ url: URL) async throws -> (URL, HTTPURLResponse) {
    guard AnswerMedia.canEmbed(url) else { throw URLError(.badURL) }
    let (file, response) = try await session.download(from: url, delegate: PhotoRequest())
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
      http.mimeType?.hasPrefix("image/") == true,
      let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= limit
    else {
      try? FileManager.default.removeItem(at: file)
      throw URLError(.cannotDecodeContentData)
    }
    return (file, http)
  }

  static func load(_ url: URL, preview: Bool = false) async throws -> UIImage {
    let (file, _) = try await download(url)
    defer { try? FileManager.default.removeItem(at: file) }
    guard
      let source = CGImageSourceCreateWithURL(file as CFURL, nil),
      let frame = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceShouldCacheImmediately: true,
          kCGImageSourceThumbnailMaxPixelSize: preview ? 1024 : 1800,
        ] as CFDictionary)
    else { throw URLError(.cannotDecodeContentData) }
    if preview && (frame.width < 240 || frame.height < 140
      || frame.width > 4 * frame.height || frame.height > 3 * frame.width) {
      throw URLError(.cannotDecodeContentData)
    }
    return UIImage(cgImage: frame)
  }
}

struct WebPhoto: View {
  @Environment(\.useDiscoveryArtwork) private var discovery
  let item: AnswerMedia
  let compact: Bool
  let open: (UIImage) -> Void
  var supplied: UIImage?
  var uncropped = false
  @State private var downloaded: UIImage?
  private var photo: UIImage? { supplied ?? downloaded }
  @State private var failed = false
  @State private var attempt = 0
  var body: some View {
    ZStack {
      if let photo {
        Button {
          open(photo)
        } label: {
          GeometryReader { frame in
            // Keep portrait covers whole. A cropped image must not intercept taps
            // on a neighbouring card outside its visible bounds.
            Image(uiImage: photo).resizable()
              .aspectRatio(contentMode: uncropped || photo.size.height > photo.size.width ? .fit : .fill)
              .frame(width: frame.size.width, height: frame.size.height)
              .clipped().allowsHitTesting(false)
          }
          .contentShape(Rectangle())
          .overlay(alignment: .bottomTrailing) {
            if !compact {
              Image(systemName: "arrow.up.left.and.arrow.down.right").glyph(13)
                .padding(10).background(.ultraThinMaterial, in: Circle()).padding(Measure.inset)
            }
          }
        }.buttonStyle(.plain).accessibilityLabel("Enlarge photo, " + item.caption)
          .accessibilityIdentifier("Open photo")
      } else if failed && compact {
        Button("Retry photo", systemImage: "arrow.clockwise") {
          failed = false
          attempt += 1
        }.labelStyle(.iconOnly).frame(minWidth: Measure.hit, minHeight: Measure.hit)
      } else if failed {
        VStack(spacing: Measure.gap) {
          Label("Photo unavailable", systemImage: "photo")
          Button("Try again") {
            failed = false
            attempt += 1
          }.buttonStyle(.bordered)
          Link("Open original", destination: item.url).font(TypeStyle.detail).underline()
        }
      } else {
        LoadingMark().accessibilityLabel("Loading photo")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task(id: attempt) {
      guard photo == nil, !failed else { return }
      do {
        let image = try await (discovery
          ? PhotoRequest.discoveryPhoto(item.url) : PhotoRequest.load(item.url))
        if !Task.isCancelled { downloaded = image }
      } catch {
        if !Task.isCancelled { failed = true }
      }
    }
  }
}

/// No error tile or empty column for a publisher that offers no usable preview.
struct VenuePhoto: View {
  @Environment(\.useDiscoveryArtwork) private var discovery
  let request: VenuePreview
  var thumbnail = true
  @State private var loaded: (AnswerMedia, UIImage)?
  private var credit: AttributedString {
    var label = AttributedString("View source")
    label.link = request.page
    return label
  }

  var body: some View {
    Group {
      if let (item, photo) = loaded {
        ReplyGallery(items: [item], citations: [:], loadPhotos: true, thumbnail: thumbnail,
          supplied: photo, credit: credit)
      } else {
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
      }
    }
    .task(id: request) {
      guard loaded == nil else { return }
      guard let item = try? await PhotoRequest.preview(request), !Task.isCancelled,
        let photo = try? await (discovery
          ? PhotoRequest.discoveryPhoto(item.url, pixels: 1024)
          : PhotoRequest.load(item.url, preview: true)), !Task.isCancelled
      else { return }
      loaded = (item, photo)
    }
  }
}

struct ReplyGallery: View {
  let items: [AnswerMedia]
  let citations: [URL: Int]
  let loadPhotos: Bool
  var thumbnail = false
  var supplied: UIImage?
  var credit: AttributedString?
  @State private var index = 0
  private struct Viewer: Identifiable {
    enum Content {
      case photo(UIImage)
      case movie(AVPlayer)
    }
    let item: AnswerMedia
    let content: Content
    var id: URL { item.url }
  }
  @State private var selected: Viewer?
  @State private var allowed = Set<URL>()

  var body: some View {
    let photos = items.filter { $0.kind == .image }
    VStack(alignment: .leading, spacing: Measure.inset) {
      if thumbnail, let item = photos.first {
        photoView(item)
          .frame(width: 108, height: 92)
          .background(Ink.surface)
          .clipShape(.rect(cornerRadius: Measure.artRadius))
      } else {
        MediaPages(captions: photos.map(\.caption), index: $index, showCaptions: false) { page in
          photoView(photos[page])
        }
      }
      ForEach(items.filter { $0.kind != .image }) { item in
        if item.kind == .video {
          Button {
            selected = Viewer(item: item, content: .movie(AVPlayer(url: item.url)))
          } label: {
            playLabel(item)
          }.buttonStyle(.plain)
        } else {
          Link(destination: item.url) { playLabel(item) }.buttonStyle(.plain)
        }
      }
    }.fullScreenCover(item: $selected) { viewer in
      let item = viewer.item
      NavigationStack {
        VStack(spacing: Measure.content) {
          Spacer(minLength: 0)
          switch viewer.content {
          case .movie(let player):
            VideoPlayer(player: player).onAppear { player.play() }.onDisappear { player.pause() }
          case .photo(let photo):
            Image(uiImage: photo).resizable().scaledToFit()
              .accessibilityLabel(item.caption).accessibilityIdentifier("Full photo")
          }
          Spacer(minLength: 0)
          Text(item.caption).font(TypeStyle.detail).padding(.horizontal)
          if let credit {
            Text(credit).font(TypeStyle.caption).foregroundStyle(Ink.secondary)
              .tint(Ink.Data.water).padding(.horizontal)
          }
          Link(destination: item.url) {
            Label(item.url.host ?? "Original", systemImage: "arrow.up.right")
              .font(TypeStyle.detail).foregroundStyle(Ink.secondary).frame(minHeight: Measure.hit)
          }
        }.background(Ink.canvas).toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Close viewer", systemImage: "xmark") { selected = nil }
          }
          ToolbarItem(placement: .primaryAction) { ShareLink(item: item.url) }
        }
      }
    }
  }

  @ViewBuilder private func photoView(_ item: AnswerMedia) -> some View {
    if allowed.contains(item.url) || loadPhotos {
      WebPhoto(item: item, compact: thumbnail, open: { photo in
        selected = Viewer(item: item, content: .photo(photo))
      }, supplied: supplied)
      .id(item.url)
    } else {
      let button = Button("Load photo from \(item.url.host ?? "")", systemImage: "photo") {
        allowed.insert(item.url)
      }
      if thumbnail {
        button.labelStyle(.iconOnly).frame(width: Measure.hit, height: Measure.hit)
      } else {
        button.padding(Measure.content)
      }
    }
  }

  private func playLabel(_ item: AnswerMedia) -> some View {
    HStack(spacing: Measure.inset) {
      Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(Ink.Data.water)
      VStack(alignment: .leading, spacing: Measure.tight) {
        Text(verbatim: item.caption).font(TypeStyle.cardTitle).multilineTextAlignment(.leading)
        let number = citations[item.url].map { " [\($0)]" } ?? ""
        Text((item.url.host ?? "Video") + number).font(TypeStyle.caption).foregroundStyle(
          Ink.secondary)
      }
      Spacer(minLength: 0)
      Image(systemName: item.kind == .watch ? "arrow.up.right" : "film").glyph(14).foregroundStyle(
        Ink.secondary)
    }.padding(Measure.content).tile().contentShape(Rectangle())
  }
}

/// A non-pannable preview lets the conversation keep vertical scrolling.
struct ReplyMap: View {
  let pins: [AnswerPlace]
  let venues: [AnswerVenue]
  let loadPreview: Bool
  let cards: PlaceCards
  @State private var detail: MKMapItem?
  @State private var expanded = false
  @State private var selected: URL?
  @State private var visible = false
  @State private var retry = 0
  @State private var checked: Set<AnswerVenue> = []
  @State private var matches: [AnswerVenue: AnswerPlace] = [:]

  private var places: [AnswerPlace] {
    AnswerPlace.pins(in: pins.map(\.id) + venues.compactMap { matches[$0]?.id })
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      if !loadPreview {
        Button("View places on map", systemImage: "map") { expanded = true }
          .frame(minHeight: Measure.hit)
      } else if !places.isEmpty {
        map(interactive: false)
          .id(places)
          .frame(height: 240)
          .clipShape(.rect(cornerRadius: Measure.cardRadius))
          .overlay(alignment: .topTrailing) {
            Button("Expand map", systemImage: "arrow.up.left.and.arrow.down.right") {
              expanded = true
            }
            .labelStyle(.iconOnly).frame(width: Measure.hit, height: Measure.hit)
            .background(.regularMaterial, in: Circle()).padding(Measure.inset)
          }
      }
      let pending = venues.filter { !checked.contains($0) }.count
      if pending > 0 {
        WorkingLabel(title: "Finding places on the map")
          .font(TypeStyle.caption).controlSize(.small).frame(minHeight: Measure.hit)
      } else {
        let missing = venues.filter { matches[$0] == nil }
        if !missing.isEmpty {
          HStack(spacing: Measure.inset) {
            Text("Couldn’t match \(missing.map(\.name).formatted(.list(type: .and))) to a single Apple Maps listing.")
              .foregroundStyle(Ink.secondary)
            Spacer(minLength: 0)
            Button("Retry") {
              checked.subtract(missing)
              retry += 1
            }
            .frame(minHeight: Measure.hit)
          }.font(TypeStyle.caption)
        }
      }
    }
    .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
    .task(id: Lookup(venues: visible && loadPreview ? venues : [], retry: retry)) {
      guard visible, loadPreview else { return }
      for venue in venues where !checked.contains(venue) {
        guard !Task.isCancelled else { return }
        let pin = await cards.pin(for: venue)
        guard !Task.isCancelled else { return }
        matches[venue] = pin
        checked.insert(venue)
      }
    }
    .fullScreenCover(isPresented: $expanded) {
      NavigationStack {
        map(interactive: true)
          .id(places)
          .mapItemDetailSheet(item: $detail, displaysMap: true)
          .safeAreaInset(edge: .bottom) {
            if let place = places.first(where: { $0.id == selected }) {
              Button {
                Task {
                  if let item = await cards.record(place.id) {
                    detail = item
                  } else {
                    await UIApplication.shared.open(place.id)
                  }
                }
              } label: {
                Label(place.name, systemImage: "info.circle")
                  .font(.headline).padding().background(.regularMaterial, in: Capsule())
              }
            }
          }
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Close map", systemImage: "xmark") { expanded = false }
            }
          }
      }
    }
  }

  private struct Lookup: Equatable {
    let venues: [AnswerVenue]
    let retry: Int
  }

  private var overview: MapCameraPosition {
    guard places.count == 1, let pin = places.first else { return .automatic }
    return .region(MKCoordinateRegion(
      center: CLLocationCoordinate2D(latitude: pin.latitude, longitude: pin.longitude),
      latitudinalMeters: 1400, longitudinalMeters: 1400))
  }

  private func map(interactive: Bool) -> some View {
    Map(initialPosition: overview, interactionModes: interactive ? .all : [], selection: $selected) {
      ForEach(places) { place in
        Marker(
          place.name,
          coordinate: CLLocationCoordinate2D(latitude: place.latitude, longitude: place.longitude)
        )
        .tint(Ink.Data.water).tag(place.id)
      }
    }
    .mapStyle(.standard(pointsOfInterest: .excludingAll))
    .onChange(of: selected) {
      // Both maps are mounted while the cover is up. Only the front one
      // may handle the selection or clear it after fetching the listing.
      guard expanded == interactive, let id = selected else { return }
      Task {
        let item = await cards.record(id)
        guard expanded == interactive, selected == id else { return }
        if let item {
          selected = nil
          if interactive { detail = item } else { cards.showing = item }
        } else if !interactive {
          expanded = true
        }
      }
    }
  }
}
