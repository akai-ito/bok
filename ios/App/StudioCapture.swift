@preconcurrency import AVFoundation
import SwiftUI
import Synchronization

// The tap runs on the audio thread. It only copies PCM into a bounded, locked buffer.
// No microphone recording is written to disk.
private final class VoiceTape: @unchecked Sendable {
  private let lock = NSLock()
  private var pcm = Data()
  private var gap = 0
  private var cut = 0
  private var problem = false
  private var level: Float = 0
  private var total = 0
  private let rate = 32_000
  private let converter: AVAudioConverter
  private let output: AVAudioFormat

  init(format: AVAudioFormat) throws {
    guard format.channelCount > 0, format.sampleRate > 0,
      let target = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16_000,
        channels: 1, interleaved: false),
      let converter = AVAudioConverter(from: format, to: target)
    else {
      throw Failure("The microphone has no usable input.")
    }
    output = target
    self.converter = converter
  }

  func receive(_ buffer: AVAudioPCMBuffer) {
    let frames = ceil(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 32
    guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(frames))
    else {
      lock.withLock { problem = true }
      return
    }
    let supplied = Mutex(false)
    var error: NSError?
    let result = converter.convert(to: out, error: &error) { _, status in
      if supplied.withLock({ wasUsed in
        defer { wasUsed = true }
        return wasUsed
      }) {
        status.pointee = .noDataNow
        return nil
      }
      status.pointee = .haveData
      return buffer
    }
    guard result != .error, let ptr = out.int16ChannelData?.pointee else {
      lock.withLock { problem = true }
      return
    }
    let n = Int(out.frameLength)
    guard n > 0 else { return }
    var power: Float = 0
    for i in 0..<n {
      let v = Float(ptr[i]) / 32768
      power += v * v
    }
    let rms = sqrt(power / Float(n))
    lock.withLock {
      level = min(1, rms * 18)
      total += n * 2
      guard pcm.count + n * 2 <= rate * 65 else {
        problem = true
        return
      }
      if rms < 0.004 {
        if pcm.isEmpty || gap >= rate { return }
        gap += n * 2
      } else {
        gap = 0
      }
      pcm.append(UnsafeBufferPointer(start: ptr, count: n))
      if cut == 0 && ((gap >= rate * 3 / 4 && pcm.count > rate) || pcm.count >= rate * 24) {
        cut = pcm.count
      }
    }
  }

  func meter() -> (Float, Int) { lock.withLock { (level, total / rate) } }

  func slice(finished: Bool) throws -> (Data, Bool) {
    try lock.withLock {
      if problem { throw Failure("The microphone couldn’t keep up. Check the words so far.") }
      if cut > 0 { return (Data(pcm.prefix(cut)), true) }
      return (pcm, finished)
    }
  }

  func commit(_ length: Int) {
    lock.withLock {
      pcm = Data(pcm.dropFirst(length))
      cut = 0
      if pcm.isEmpty {
        gap = 0
      } else if pcm.count >= rate * 24 {
        cut = rate * 24
      } else if gap >= rate * 3 / 4 {
        cut = pcm.count
      }
    }
  }
}

@MainActor private final class StudioMic {
  private var engine: AVAudioEngine?

  func start() throws -> VoiceTape {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(
      .playAndRecord, mode: .default, options: [.allowBluetoothHFP, .defaultToSpeaker])
    try session.setActive(true)
    do {
      let audio = AVAudioEngine()
      let node = audio.inputNode
      let format = node.outputFormat(forBus: 0)
      let tape = try VoiceTape(format: format)
      node.installTap(onBus: 0, bufferSize: 2048, format: format) { @Sendable buffer, _ in
        tape.receive(buffer)
      }
      engine = audio
      audio.prepare()
      try audio.start()
      return tape
    } catch {
      stop()
      try? session.setActive(false, options: .notifyOthersOnDeactivation)
      throw error
    }
  }

  func stop() {
    guard let engine else { return }
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    self.engine = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}

struct StudioCapture: View {
  let onFinish: (String) -> Void
  let onEdit: (String) -> Void
  let onCancel: () -> Void
  var onPracticeSample: ((Data) -> Void)? = nil
  @Environment(Session.self) private var session
  @Environment(\.scenePhase) private var phase
  @State private var mic = StudioMic()
  @State private var tape: VoiceTape?
  @State private var confirmed = ""
  @State private var provisional = ""
  @State private var finishing = false
  @State private var editing = false
  @State private var ended = false
  @State private var error: String?
  @State private var seconds = 0
  @State private var amplitude: Float = 0
  @Environment(\.accessibilityReduceMotion) private var quiet

  private var full: String {
    [confirmed, provisional].filter { !$0.isEmpty }.joined(separator: " ")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.content) {
      HStack {
        Label(
          finishing
            ? "Finishing" : ended ? "Stopped" : tape == nil ? "Starting" : "Listening on Studio",
          systemImage: ended ? "mic.slash" : "waveform"
        ).foregroundStyle(Ink.Data.water)
        Spacer()
        Text(String(format: "%d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
      }.font(TypeStyle.detail)
      if !ended {
        ProgressView(value: Double(amplitude)).tint(Ink.Data.water)
          .accessibilityHidden(true).opacity(quiet ? 0 : 1)
      }
      ScrollViewReader { proxy in
        ScrollView {
          if full.isEmpty {
            Text("Take your time. Tap Finish when you’re done.").foregroundStyle(Ink.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)
          } else {
            Text(
              "\(Text(verbatim: confirmed)) \(Text(verbatim: provisional).foregroundColor(Ink.passage))"
            )
            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
          }
          Color.clear.frame(height: 1).id("end")
        }.onChange(of: full) { proxy.scrollTo("end") }
      }.frame(maxHeight: 136)
      if let error { Text(error).font(TypeStyle.detail).foregroundStyle(Ink.secondary) }
      HStack(spacing: Measure.content) {
        Button("Cancel") {
          stop()
          onCancel()
        }
        Spacer()
        if !full.isEmpty || tape != nil {
          Button("Edit") {
            if ended { onEdit(full) } else { finish(edit: true) }
          }.disabled(finishing || (ended && full.isEmpty))
        }
        if !ended {
          Button("Finish", systemImage: "arrow.up") { finish(edit: false) }
            .buttonStyle(.borderedProminent).tint(Ink.Data.water).foregroundStyle(Ink.canvas)
            .disabled(tape == nil || finishing)
        }
      }.frame(minHeight: Measure.hit)
    }.padding(Measure.content).background(Ink.underlay, in: .rect(cornerRadius: 22))
      .task { await capture() }
      .task {
        while !Task.isCancelled && !ended {
          if let tape { (amplitude, seconds) = tape.meter() }
          do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        }
      }
      .onDisappear { stop() }
      .onChange(of: phase) { if phase == .background { interrupt() } }
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification))
    { _ in interrupt() }
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification))
    { note in
      if note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
      {
        interrupt()
      }
    }
  }

  private func stop() {
    ended = true
    finishing = false
    mic.stop()
    tape = nil
  }

  private func interrupt() {
    guard !ended else { return }
    stop()
    error = "Recording stopped. Check the text before continuing."
  }

  private func finish(edit: Bool) {
    editing = edit
    finishing = true
    mic.stop()
  }

  private func capture() async {
    struct Transcript: Decodable, Sendable { let text: String }
    guard let connection = session.connection else {
      stop()
      error = "Connect to Bok first."
      return
    }
    guard await AVAudioApplication.requestRecordPermission() else {
      stop()
      error = "Allow microphone access in Settings to speak to Bok."
      return
    }
    guard !Task.isCancelled, !ended, phase != .background else { return }
    do {
      let stream = try mic.start()
      tape = stream
      var last = 0
      var attempt = Data()
      var canReplay = onPracticeSample != nil
      while !ended && !Task.isCancelled {
        let (audio, final) = try stream.slice(finished: finishing)
        if audio.count < 3200 && finishing { break }
        if audio.count < 3200 || (!final && audio.count - last < 32_000) {
          try await Task.sleep(for: .milliseconds(120))
          continue
        }
        let response: Transcript = try await connection.fetch(
          "voice/listen", method: "POST",
          json: JSONEncoder().encode(["pcm": audio.base64EncodedString()]))
        guard !ended, !Task.isCancelled, connection == session.connection else {
          interrupt()
          return
        }
        let value = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { provisional = value }
        if final {
          if !provisional.isEmpty {
            confirmed = full
            provisional = ""
          }
          if canReplay {
            if attempt.count + audio.count <= 3_840_000 {
              attempt.append(audio)
            } else {
              canReplay = false
              attempt.removeAll()
            }
          }
          stream.commit(audio.count)
          last = 0
        } else {
          last = audio.count
        }
      }
      guard !ended, finishing, !Task.isCancelled, phase == .active, connection == session.connection
      else {
        interrupt()
        return
      }
      stop()
      guard !full.isEmpty else {
        error = "No words came through. Try again."
        return
      }
      if canReplay && !attempt.isEmpty { onPracticeSample?(attempt) }
      if editing { onEdit(full) } else { onFinish(full) }
    } catch {
      guard !Task.isCancelled, !ended else { return }
      stop()
      self.error =
        "Recording stopped. Check the microphone and Studio connection. Nothing was sent to chat."
    }
  }
}
