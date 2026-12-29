import Foundation

/// Mono 16-bit PCM at 16 kHz. Keep accepting audio while a completed segment is decoded.
public struct SpeechBuffer: Sendable {
  public static let bytesPerSecond = 32_000
  public static let minimumBytes = bytesPerSecond / 10
  private static let segmentLimit = 24 * bytesPerSecond
  private var pcm = Data()
  private var gap = 0
  private var cut = 0

  public init() {}

  public mutating func append(_ samples: UnsafeBufferPointer<Int16>, quiet: Bool) -> Bool {
    let bytes = samples.count * 2
    guard pcm.count + bytes <= Self.bytesPerSecond * 65 else { return false }
    if quiet {
      if pcm.isEmpty || gap >= Self.bytesPerSecond { return true }
      gap += bytes
    } else {
      gap = 0
    }
    pcm.append(samples)
    markBoundary()
    return true
  }

  private mutating func markBoundary() {
    if cut == 0
      && (pcm.count >= Self.segmentLimit
        || (gap >= Self.bytesPerSecond * 3 / 4 && pcm.count > Self.bytesPerSecond))
    {
      cut = min(pcm.count, Self.segmentLimit)
    }
  }

  public mutating func pause() {
    if cut == 0 && pcm.count >= Self.minimumBytes { cut = pcm.count }
  }

  public func slice(finished: Bool) -> (Data, Bool) {
    if cut > 0 { return (Data(pcm.prefix(cut)), true) }
    return (pcm, finished)
  }

  public mutating func commit(_ length: Int) {
    pcm = Data(pcm.dropFirst(length))
    cut = 0
    // Silence left behind by a slow decode isn't a second utterance. Freezing a
    // sub-100 ms tail here would permanently block the next phrase behind it.
    if gap >= pcm.count {
      pcm.removeAll(keepingCapacity: true)
      gap = 0
    }
    markBoundary()
  }
}
