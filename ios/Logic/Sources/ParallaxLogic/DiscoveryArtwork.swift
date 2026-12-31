import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// Public discovery artwork only. The compressed original can serve multiple
/// displays, but the magazine never needs to hold full-size reader bitmaps.
public actor DiscoveryArtwork {
  public struct Rating: Codable, Sendable, Equatable {
    public let quality: Float
    public let utility: Bool
    public init(quality: Float, utility: Bool) {
      self.quality = quality
      self.utility = utility
    }
  }

  public struct Download: Sendable {
    let bytes: Data
    let lifetime: TimeInterval

    public init(bytes: Data, cacheControl: String?, age: TimeInterval = 0) {
      self.bytes = bytes
      let directives = (cacheControl ?? "").lowercased().split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespaces) }
      var seconds: TimeInterval = 7 * 24 * 3600
      for directive in directives {
        if directive == "no-store" || directive.hasPrefix("no-cache") || directive.hasPrefix("private") {
          seconds = 0
        } else if directive.hasPrefix("max-age=") {
          let value = directive.dropFirst(8).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
          seconds = min(seconds, TimeInterval(value) ?? 0)
        }
      }
      lifetime = max(0, seconds - max(0, age))
    }
  }

  public struct Frame: Sendable {
    public let image: CGImage
    public let rating: Rating?
  }

  private final class Decoded {
    let frame: Frame
    let expires: Date
    init(_ frame: Frame, _ expires: Date) {
      self.frame = frame
      self.expires = expires
    }
  }

  private struct Original: Codable, Sendable {
    let bytes: Data
    let expires: Date
    var rating: Rating?
  }

  private let memory = NSCache<NSString, Decoded>()
  private var requests: [URL: Task<Original, Error>] = [:]
  private let directory: URL
  private let capacity: Int
  private var generation = 0
  private let fetch: @Sendable (URL) async throws -> Download
  private let score: @Sendable (CGImage) -> Rating?
  private let clock: @Sendable () -> Date

  public init(
    directory: URL, capacity: Int = 160 * 1024 * 1024,
    clock: @escaping @Sendable () -> Date = { Date() },
    fetch: @escaping @Sendable (URL) async throws -> Download,
    score: @escaping @Sendable (CGImage) -> Rating?
  ) {
    self.directory = directory
    self.capacity = capacity
    self.clock = clock
    self.fetch = fetch
    self.score = score
    memory.totalCostLimit = 56 * 1024 * 1024
  }

  public func clear() {
    generation += 1
    for task in requests.values { task.cancel() }
    requests.removeAll()
    memory.removeAllObjects()
    try? FileManager.default.removeItem(at: directory)
  }

  public func frame(_ url: URL, pixels: Int, compare: Bool = false) async throws -> Frame {
    try Task.checkCancellation()
    guard AnswerMedia.canEmbed(url), (1...1800).contains(pixels) else { throw URLError(.badURL) }
    let hash = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    let key = "\(pixels)-\(hash)" as NSString
    if let cached = hit(key, compare) { return cached }
    let file = directory.appendingPathComponent(hash)
    if var stored = read(file), let image = decode(stored.bytes, pixels) {
      let missing = compare && stored.rating == nil
      if missing {
        stored.rating = score(image)
        if stored.rating != nil { write(stored, to: file) }
      }
      return remember(image, stored, key)
    }

    let version = generation
    var original = try await download(url)
    guard generation == version else { throw CancellationError() }
    if let cached = hit(key, compare) { return cached }
    // Another size of the same photo can finish during this await.
    if let stored = read(file) { original = stored }
    guard let image = decode(original.bytes, pixels) else { throw URLError(.cannotDecodeContentData) }
    if compare && original.rating == nil { original.rating = score(image) }
    if original.expires > clock() { write(original, to: file) }
    return remember(image, original, key)
  }

  private func hit(_ key: NSString, _ compare: Bool) -> Frame? {
    guard let cached = memory.object(forKey: key), cached.expires > clock(),
      !compare || cached.frame.rating != nil else { return nil }
    return cached.frame
  }

  private func remember(_ image: CGImage, _ original: Original, _ key: NSString) -> Frame {
    let frame = Frame(image: image, rating: original.rating)
    if original.expires > clock() {
      memory.setObject(Decoded(frame, original.expires), forKey: key,
        cost: image.bytesPerRow * image.height)
    }
    return frame
  }

  /// Navigating into a story must not cancel a transfer the reader can reuse.
  private func download(_ url: URL) async throws -> Original {
    if let task = requests[url] { return try await task.value }
    let version = generation
    let task = Task { [fetch, clock] in
      let data = try await fetch(url)
      try Task.checkCancellation()
      return Original(bytes: data.bytes, expires: clock().addingTimeInterval(data.lifetime))
    }
    requests[url] = task
    defer { if generation == version { requests[url] = nil } }
    return try await task.value
  }

  private func decode(_ data: Data, _ pixels: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: pixels,
    ] as CFDictionary)
  }

  private func read(_ url: URL) -> Original? {
    guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
    guard let original = try? PropertyListDecoder().decode(Original.self, from: bytes),
      original.expires > clock() else {
      try? FileManager.default.removeItem(at: url)
      return nil
    }
    return original
  }

  private func write(_ original: Original, to file: URL) {
    let manager = FileManager.default
    do {
      let data = try PropertyListEncoder().encode(original)
      guard data.count <= capacity else { return }
      try manager.createDirectory(at: directory, withIntermediateDirectories: true)
      #if os(iOS)
      try data.write(to: file, options: [.atomic, .completeFileProtection])
      #else
      try data.write(to: file, options: .atomic)
      #endif
      let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
      let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
      var total = 0
      var entries: [(URL, Int, Date)] = []
      for url in files {
        guard let info = try? url.resourceValues(forKeys: keys), let size = info.fileSize else { continue }
        entries.append((url, size, info.contentModificationDate ?? .distantPast))
        total += size
      }
      if total > capacity {
        for (url, size, _) in entries.sorted(by: { $0.2 < $1.2 }) {
          if total <= capacity { break }
          try manager.removeItem(at: url)
          total -= size
        }
      }
    } catch {
      // A full or locked caches directory must not hide an already decoded picture.
    }
  }
}
