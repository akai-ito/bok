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
