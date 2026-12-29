import Foundation

/// Studio emits a canonical mono, 16-bit PCM WAV. Preserve breaths but avoid adding
/// the model's full leading and trailing silence at every sentence boundary.
public struct VoiceClip: Sendable {
  public let rate: Int
  public let samples: ArraySlice<Int16>

  public init?(wav: Data) {
    guard wav.count > 44, wav.count.isMultiple(of: 2) else { return nil }
    let data = Data(wav)
    func uint(_ offset: Int) -> Int {
      Int(
        data.withUnsafeBytes {
          UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        })
    }
    guard data.starts(with: "RIFF".utf8), data[8..<16].elementsEqual("WAVEfmt ".utf8),
      uint(16) == 16, uint(20) == 0x0001_0001, uint(32) == 0x0010_0002,
      data[36..<40].elementsEqual("data".utf8), uint(40) == data.count - 44
    else { return nil }
    let hz = uint(24)
    guard (8000...48000).contains(hz), data.count - 44 <= 100 * hz else { return nil }
    var pcm = [Int16](repeating: 0, count: (data.count - 44) / 2)
    _ = pcm.withUnsafeMutableBytes { data.copyBytes(to: $0, from: 44..<data.count) }
    guard let start = pcm.firstIndex(where: { $0.magnitude > 72 }),
      let end = pcm.lastIndex(where: { $0.magnitude > 72 })
    else { return nil }
    rate = hz
    samples = pcm[max(0, start - hz / 20)..<min(pcm.count, end + 1 + hz * 16 / 100)]
  }
}
