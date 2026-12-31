import CoreGraphics
import Foundation
import ImageIO
import ParallaxLogic
import Testing
import os

private final class ArtworkFixture: Sendable {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let url = URL(string: "https://example.org/photo.jpg")!
  let requests = OSAllocatedUnfairLock(initialState: 0)
  let analyses = OSAllocatedUnfairLock(initialState: 0)
  let time = OSAllocatedUnfairLock(initialState: Date())
  let data: Data

  init() {
    let context = CGContext(data: nil, width: 100, height: 50, bitsPerComponent: 8, bytesPerRow: 400,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let buffer = NSMutableData()
    let destination = CGImageDestinationCreateWithData(buffer, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(destination))
    data = buffer as Data
  }

  func cache(policy: String? = nil, invalidFirst: Bool = false, capacity: Int = 8192) -> DiscoveryArtwork {
    DiscoveryArtwork(directory: directory, capacity: capacity, clock: { self.time.withLock { $0 } },
      fetch: { _ in
        let count = self.requests.withLock { $0 += 1; return $0 }
        try await Task.sleep(for: .milliseconds(8))
        return DiscoveryArtwork.Download(bytes: invalidFirst && count == 1 ? Data([0]) : self.data,
          cacheControl: policy)
      }, score: { _ in
        self.analyses.withLock { $0 += 1 }
        return .init(quality: 0.7, utility: false)
      })
  }

  deinit { try? FileManager.default.removeItem(at: directory) }
}

@Test func storyAndMagazineShareOneDownloadAndRatingAcrossRelaunch() async throws {
  let fixture = ArtworkFixture()
  let cache = fixture.cache()
  async let a = cache.frame(fixture.url, pixels: 30, compare: true)
  async let b = cache.frame(fixture.url, pixels: 100)
  async let c = cache.frame(fixture.url, pixels: 30, compare: true)
  let (first, full, again) = try await (a, b, c)
  #expect(first.image.width == 30)
  #expect(full.image.width == 100)
  #expect(first.rating == again.rating)
  let after = try await fixture.cache().frame(fixture.url, pixels: 60, compare: true)
  #expect(after.rating == first.rating)
  #expect(fixture.requests.withLock { $0 } == 1)
  #expect(fixture.analyses.withLock { $0 } == 1)
}

@Test func expiredCorruptAndUncacheableArtIsRequestedAgain() async throws {
  let fixture = ArtworkFixture()
  let cache = fixture.cache(policy: "public, max-age=60")
  _ = try await cache.frame(fixture.url, pixels: 50)
  fixture.time.withLock { $0.addTimeInterval(61) }
  _ = try await cache.frame(fixture.url, pixels: 50)
  #expect(fixture.requests.withLock { $0 } == 2)
  let files = try FileManager.default.contentsOfDirectory(at: fixture.directory, includingPropertiesForKeys: nil)
  #expect(files.count == 1)
  let file = try #require(files.first)
  #expect(!file.lastPathComponent.contains("photo"))
  try Data([0]).write(to: file)
  let privateCache = fixture.cache(policy: "no-store")
  for _ in 0..<2 { _ = try await privateCache.frame(fixture.url, pixels: 50) }
  #expect(fixture.requests.withLock { $0 } == 4)
  #expect(!FileManager.default.fileExists(atPath: file.path))
}

@Test func pausedTransferCannotRepopulateCacheAfterSignOut() async throws {
  let fixture = ArtworkFixture()
  let cache = fixture.cache()
  let work = Task { try await cache.frame(fixture.url, pixels: 50) }
  while fixture.requests.withLock({ $0 }) == 0 { await Task.yield() }
  await cache.clear()
  _ = await work.result
  #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))
  _ = try await cache.frame(fixture.url, pixels: 50)
  #expect(fixture.requests.withLock { $0 } == 2)
}

@Test func artworkRetryAndDiskEviction() async throws {
  let fixture = ArtworkFixture()
  let cache = fixture.cache(invalidFirst: true, capacity: fixture.data.count + 400)
  await #expect(throws: URLError.self) {
    try await cache.frame(fixture.url, pixels: 50)
  }
  _ = try await cache.frame(fixture.url, pixels: 50)
  _ = try await cache.frame(fixture.url.appendingPathExtension("png"), pixels: 50)
  await #expect(throws: URLError.self) {
    try await cache.frame(URL(string: "http://localhost/test.png")!, pixels: 50)
  }
  let files = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
  #expect(files.count == 1)
  #expect(fixture.requests.withLock { $0 } == 3)
}
