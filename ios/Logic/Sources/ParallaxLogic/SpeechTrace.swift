import Foundation

/// At 16 kHz, one bar describes 24 ms of sound regardless of tap or display cadence.
public struct SpeechTrace: Sendable {
  public private(set) var levels: [Float] = []
  public private(set) var count = 0
  private var energy: Float = 0
  private var frames = 0
  private var ceiling: Float = -24
  private static let window = 384

  public init() { levels.reserveCapacity(160) }

  public mutating func append(_ samples: UnsafeBufferPointer<Int16>) {
    for sample in samples {
      let amplitude = Float(sample) / 32768
      energy += amplitude * amplitude
      frames += 1
      if frames == Self.window {
        let db = 10 * log10(max(energy / Float(frames), 1e-8))
        // Follow changes in mic distance slowly. Preserve ordinary syllable dynamics.
        ceiling = max(-24, ceiling - 0.07, db)
        let floor = max(-57, ceiling - 36)
        let level = max(0, (db - floor) / (ceiling - floor))
        if levels.count == 160 { levels.removeFirst() }
        levels.append(level * level)
        count += 1
        energy = 0
        frames = 0
      }
    }
  }
}
