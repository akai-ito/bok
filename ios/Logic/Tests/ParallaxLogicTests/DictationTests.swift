import Foundation
import ParallaxLogic
import Testing

@Test func spokenDraftSurvivesEditsOnlyOnItsOwnPage() throws {
  var book = DraftBook<String>()
  book.text = "The light house"
  book.markDictated()
  book.text = "The lighthouse"
  book.leave(thread: "a")
  book.text = "A typed reply"
  let typed = book.submit()
  #expect(typed?.dictated == false)
  book.resume(thread: "a")
  let spoken = book.submit()
  #expect(spoken?.dictated == true)
  #expect(!book.current.dictated)
  book.text = "A second voice turn"
  book.markDictated()
  book.text = ""
  book.text = "Unrelated"
  #expect(!book.current.dictated)
}

@Test func speechBoundsAndPacing() throws {
  func wave(_ samples: [Int16]) -> Data {
    var data = Data("RIFF".utf8)
    func write(_ n: UInt32) { withUnsafeBytes(of: n.littleEndian) { data.append(contentsOf: $0) } }
    write(UInt32(36 + samples.count * 2))
    data.append(Data("WAVEfmt ".utf8))
    write(16)
    write(65537)
    write(16000)
    write(32000)
    write(0x100002)
    data.append(Data("data".utf8))
    write(UInt32(samples.count * 2))
    samples.withUnsafeBytes { data.append(contentsOf: $0) }
    return data
  }
  let quiet = Array(repeating: Int16(0), count: 4000)
  let data = wave(quiet + [.min] + quiet + [.max] + quiet)
  let clip = try #require(VoiceClip(wav: data))
  #expect(clip.samples.count == 800 + 4002 + 2560)
  #expect(clip.samples.contains(.min))
  #expect(VoiceClip(wav: wave(quiet)) == nil)
  #expect(VoiceClip(wav: data.dropLast(4)) == nil)
  #expect(VoiceClip(wav: Data()) == nil)
}

@Test func waveformTracksSyllablesBetweenScreenUpdates() {
  let samples: [Int16] = [0, 240, 1400, 8500, 40, 0].flatMap { n in
    Array(repeating: Int16(n), count: 384)
  }
  var trace = SpeechTrace()
  samples.withUnsafeBufferPointer { trace.append($0) }
  #expect(trace.levels.count == 6)
  #expect(trace.levels[0] == 0)
  #expect(trace.levels[1] > 0 && trace.levels[1] < trace.levels[2])
  #expect(trace.levels[2] < trace.levels[3])
  #expect(trace.levels.suffix(2) == [0, 0])
  var split = SpeechTrace()
  for start in stride(from: 0, to: samples.count, by: 317) {
    samples[start..<min(samples.count, start + 317)].withUnsafeBufferPointer { split.append($0) }
  }
  #expect(split.levels == trace.levels)
  let quiet = Array(repeating: Int16(0), count: 16_000)
  for _ in 0..<10 { quiet.withUnsafeBufferPointer { trace.append($0) } }
  #expect(trace.levels.count <= 160 && trace.levels.allSatisfy { $0 == 0 })
}

@Test func pauseDuringRecognitionDoesNotBlockTheNextPhrase() {
  for delayedSpeech in [false, true] {
    var buffer = SpeechBuffer()
    func add(_ value: Int16, _ frames: Int) {
      let ok = Array(repeating: value, count: frames).withUnsafeBufferPointer {
        buffer.append($0, quiet: value == 0)
      }
      #expect(ok)
    }
    add(600, 16_000)
    add(0, 12_000)
    let (first, final) = buffer.slice(finished: false)
    #expect(final && first.count == 56_000)
    add(0, 512)
    if delayedSpeech { add(800, 8_000) }
    buffer.commit(first.count)
    if !delayedSpeech { #expect(buffer.slice(finished: false).0.isEmpty) }
    add(900, 16_000)
    let (second, frozen) = buffer.slice(finished: false)
    #expect(!frozen)
    #expect(second.count == (delayedSpeech ? 49_024 : 32_000))
    buffer.pause()
    #expect(buffer.slice(finished: false).1)
  }
}
