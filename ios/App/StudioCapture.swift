@preconcurrency import AVFoundation
import ParallaxLogic
import SwiftUI
import os

// The tap runs on the audio thread. It only copies PCM into a bounded, locked buffer.
// No microphone recording is written to disk.
private final class VoiceTape: @unchecked Sendable {
  private let lock = NSLock()
  private var buffer = SpeechBuffer()
  private var problem = false
  private var muted = false
  private var trace = SpeechTrace()
  private var total = 0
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

  func mute(_ value: Bool) {
    lock.withLock {
      muted = value
      trace = SpeechTrace()
      if value { buffer.pause() }
    }
  }

  func receive(_ buffer: AVAudioPCMBuffer) {
    let frames = ceil(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 32
    guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(frames))
    else {
      lock.withLock { problem = true }
      return
    }
    let supplied = OSAllocatedUnfairLock(initialState: false)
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
      guard !muted else { return }
      let samples = UnsafeBufferPointer(start: ptr, count: n)
      trace.append(samples)
      total += n * 2
      if !self.buffer.append(samples, quiet: rms < 0.004) { problem = true }
    }
  }

  func meter() -> (SpeechTrace, Int) {
    lock.withLock { (trace, total / SpeechBuffer.bytesPerSecond) }
  }

  func slice(finished: Bool) throws -> (Data, Bool) {
    try lock.withLock {
      if problem { throw Failure("The microphone couldn’t keep up. Check the words so far.") }
      return buffer.slice(finished: finished)
    }
  }

  func commit(_ length: Int) {
    lock.withLock { buffer.commit(length) }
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
      node.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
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

  func pause() { engine?.pause() }
  func resume() throws { try engine?.start() }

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
  var chat = false
  var review = false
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
  @State private var muted = false
  @State private var trace = SpeechTrace()
  @State private var transcriptHeight: CGFloat = 44
  @State private var scrolled = false
  @Environment(\.solidControls) private var solid
  @Environment(\.accessibilityReduceMotion) private var quiet

  private var full: String {
    [confirmed, provisional].filter { !$0.isEmpty }.joined(separator: " ")
  }

  private var status: String {
    if finishing { return editing ? "Preparing text" : "Finishing" }
    if ended { return "Stopped" }
    if muted { return "Microphone muted" }
    return tape == nil ? "Starting" : "Listening on Studio"
  }

  private func toggleMute() {
    guard let tape, !ended, !finishing else { return }
    if muted {
      do {
        try mic.resume()
        tape.mute(false)
        muted = false
      } catch { interrupt() }
    } else {
      tape.mute(true)
      mic.pause()
      muted = true
      trace = SpeechTrace()
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.gap) {
      HStack(spacing: Measure.gap) {
        Circle().fill(muted || ended ? Ink.secondary : VoiceStyle.sky)
          .frame(width: 7, height: 7)
        Text(status).font(.subheadline.weight(.medium))
          .foregroundStyle(muted || ended ? Ink.secondary : VoiceStyle.sky)
        Spacer(minLength: 0)
        Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
          .monospacedDigit().foregroundStyle(Ink.secondary).font(.subheadline)
        if !ended {
          Button(action: toggleMute) {
            Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
              .foregroundStyle(muted ? Ink.canvas : VoiceStyle.sky)
              .frame(width: Measure.hit, height: Measure.hit)
              .background(muted ? VoiceStyle.sky : Ink.quietControl, in: Circle())
          }.accessibilityLabel(muted ? "Unmute" : "Mute")
            .disabled(tape == nil || finishing)
        }
      }
      ScrollViewReader { proxy in
        ScrollView {
          Group {
            if full.isEmpty {
              Text(muted ? "Unmute when you’re ready." : "Take your time. I’ll wait for you.")
                .foregroundStyle(Ink.secondary)
            } else {
              VoiceWords(text: full, settled: ended || muted || finishing)
            }
          }.font(.body).lineSpacing(4).frame(maxWidth: .infinity, alignment: .leading)
          Color.clear.frame(height: 1).id("end")
        }
        .onScrollGeometryChange(for: CGFloat.self) {
          ceil($0.contentSize.height)
        } action: { _, height in
          transcriptHeight = height
        }
        .onScrollGeometryChange(for: Bool.self) {
          $0.contentOffset.y > 8
        } action: { _, pastTop in
          scrolled = pastTop
        }
        .mask {
          if scrolled && !solid {
            LinearGradient(
              stops: [.init(color: .clear, location: 0), .init(color: .white, location: 0.12)],
              startPoint: .top, endPoint: .bottom)
          } else {
            Color.white
          }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onChange(of: full) {
          withAnimation(quiet ? nil : .easeOut(duration: 0.22)) {
            proxy.scrollTo("end", anchor: .bottom)
          }
        }
      }.frame(height: min(chat ? 158 : 82, max(44, transcriptHeight)))
        .animation(quiet ? nil : .easeOut(duration: 0.18), value: transcriptHeight)
      VoiceBars(levels: trace.levels, count: trace.count, quiet: ended || muted || finishing)
        .padding(.top, Measure.tight)
      if let error { Text(error).font(TypeStyle.detail).foregroundStyle(Ink.secondary) }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Measure.gap) { actions }.fixedSize(horizontal: false, vertical: true)
        VStack(spacing: Measure.gap) { actions }
      }.padding(.top, Measure.gap)
    }.voicePanel().tint(VoiceStyle.sky)
      .task { await capture() }
      .task {
        while !Task.isCancelled && !ended {
          if let tape, !muted && !finishing {
            let (snapshot, time) = tape.meter()
            if seconds != time { seconds = time }
            if !quiet && trace.count != snapshot.count { trace = snapshot }
          }
          do { try await Task.sleep(for: .milliseconds(quiet ? 250 : 32)) } catch { return }
        }
      }
      .onDisappear { stop() }
      .onChange(of: session.liveVoice != nil) { _, live in
        if live { interrupt() }
      }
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

  @ViewBuilder private var actions: some View {
    Button("Cancel") {
      stop()
      onCancel()
    }.buttonStyle(VoiceAction(role: .plain))
    if !full.isEmpty || tape != nil {
      Button("Edit") {
        if ended { onEdit(full) } else { finish(edit: true) }
      }.buttonStyle(VoiceAction()).disabled(finishing || (ended && full.isEmpty))
    }
    if !ended {
      Spacer(minLength: 0)
      Button {
        finish(edit: false)
      } label: {
        HStack(spacing: Measure.tight) {
          Text(review ? "Review" : "Finish")
          Image(systemName: review ? "arrow.right" : chat ? "arrow.up" : "checkmark")
        }.fixedSize()
      }.accessibilityLabel(review ? "Review" : "Finish")
        .buttonStyle(VoiceAction(role: .primary, recording: true)).disabled(
          tape == nil || finishing)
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
    guard !Task.isCancelled, !ended, phase != .background, session.liveVoice == nil else { return }
    do {
      let stream = try mic.start()
      tape = stream
      var last = 0
      var attempt = Data()
      var canReplay = onPracticeSample != nil
      while !ended && !Task.isCancelled {
        let (audio, final) = try stream.slice(finished: finishing)
        if audio.count < SpeechBuffer.minimumBytes && finishing { break }
        if audio.count < SpeechBuffer.minimumBytes
          || (!final && audio.count - last < SpeechBuffer.bytesPerSecond)
        {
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
        // A final non-speech result invalidates a tentative decoding of that segment.
        // The previous confirmed segments belong to the user and stay untouched.
        if final || !value.isEmpty { provisional = value }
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
