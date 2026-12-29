import AVFAudio
import NaturalLanguage
import ParallaxLogic
import SwiftUI

@MainActor @Observable private final class SpeechQueue {
  private let engine = AVAudioEngine()
  private let player = AVAudioPlayerNode()
  private var format: AVAudioFormat?
  private var epoch = UUID()
  private(set) var paused = false
  private(set) var queued = 0
  private(set) var current = 0
  private(set) var finished = false
  private var last = false
  private var active = false

  func start(at index: Int) {
    stop()
    current = index
    paused = false
    last = false
    finished = false
  }

  func toggle() {
    paused.toggle()
    guard queued > 0, engine.isRunning else { return }
    if paused { player.pause() } else { player.play() }
  }

  func stop() {
    epoch = UUID()
    queued = 0
    if format != nil {
      player.stop()
      engine.stop()
    }
    if active {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      active = false
    }
  }

  func append(_ clip: VoiceClip, final: Bool) throws {
    guard let source = AVAudioFormat(standardFormatWithSampleRate: Double(clip.rate), channels: 1),
      let buffer = AVAudioPCMBuffer(
        pcmFormat: source, frameCapacity: AVAudioFrameCount(clip.samples.count)),
      let output = buffer.floatChannelData?[0]
    else { throw Failure("Invalid audio.") }
    for (i, sample) in clip.samples.enumerated() { output[i] = Float(sample) / 32768 }
    buffer.frameLength = buffer.frameCapacity

    if format == nil {
      engine.attach(player)
      engine.connect(player, to: engine.mainMixerNode, format: source)
      format = source
    }
    guard source == format else { throw Failure("Audio format changed.") }
    if !active {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .spokenAudio)
      try session.setActive(true)
      active = true
      engine.prepare()
      try engine.start()
    }
    let ticket = epoch
    queued += 1
    last = final
    // Queue PCM on one audio clock. The completion updates captions only.
    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
      Task { @MainActor in
        guard let self, self.epoch == ticket else { return }
        self.queued -= 1
        if self.last && self.queued == 0 {
          self.finished = true
          self.stop()
        } else {
          self.current += 1
        }
      }
    }
    if !paused && !player.isPlaying { player.play() }
  }
}

struct StudioReader: View {
  let text: String
  let onClose: () -> Void
  var language: String?
  var prefs = SpokenPreferences()
  @State private var detected = "English"

  private var readingLanguage: String {
    if let language { return language }
    if prefs.voxtral || ["French", "Spanish"].contains(detected) { return detected }
    return "English"
  }

  private static func languageOfReply(_ text: String) -> String {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(String(text.prefix(2400)))
    guard let lang = recognizer.dominantLanguage,
      (recognizer.languageHypotheses(withMaximum: 1)[lang] ?? 0) > 0.8
    else { return "English" }
    return [
      NLLanguage.french: "French", .spanish: "Spanish", .german: "German",
      .italian: "Italian", .portuguese: "Portuguese", .dutch: "Dutch", .hindi: "Hindi",
      .arabic: "Arabic",
    ][lang] ?? "English"
  }
  @Environment(Session.self) private var model
  @Environment(\.scenePhase) private var phase
  @State private var player = SpeechQueue()
  @State private var lines: [String] = []
  @State private var issue: String?
  @State private var generation = UUID()
  @State private var first = 0
  @State private var cache: [Int: Data] = [:]

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.inset) {
      HStack {
        VoiceChoice(language: readingLanguage)
        Spacer()
        if player.queued == 0 && !player.finished && issue == nil {
          LoadingMark().accessibilityLabel("Preparing audio")
        }
        if lines.count > 1 {
          Text("\(min(lines.count,player.current+1)) of \(lines.count)").font(TypeStyle.detail)
            .foregroundStyle(Ink.secondary)
        }
      }
      if let issue {
        Text(issue).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      } else if lines.indices.contains(player.current) {
        ScrollView {
          Text(verbatim: lines[player.current]).lineSpacing(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.id(player.current).frame(height: 112)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Measure.gap) { controls }
        VStack(spacing: Measure.gap) { controls }
      }
    }.voicePanel()
      .task(id: generation) {
        if language == nil && lines.isEmpty { detected = Self.languageOfReply(text) }
        await read(generation)
      }
      .onChange(of: prefs.request("", language: "")) { restart(changedVoice: true) }
      .onChange(of: model.liveVoice != nil, initial: true) { _, live in if live { close() } }
      .onChange(of: phase) { if phase == .background { close() } }
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification))
    { _ in close() }
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification))
    { note in
      if note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
      {
        close()
      }
    }
      .onDisappear { player.stop() }
  }

  @ViewBuilder private var controls: some View {
    if player.finished || issue != nil {
      Button(issue == nil ? "Replay" : "Retry") { restart(changedVoice: false) }.buttonStyle(
        VoiceAction())
    } else {
      Button(player.paused ? "Resume" : "Pause") { player.toggle() }.buttonStyle(VoiceAction())
    }
    Button(player.finished ? "Done" : "Stop") { close() }.buttonStyle(VoiceAction(role: .plain))
  }

  private func close() {
    player.stop()
    onClose()
  }

  private func restart(changedVoice: Bool) {
    first = player.finished ? 0 : player.current
    player.stop()
    if changedVoice { cache.removeAll() }
    issue = nil
    generation = UUID()
  }

  private func read(_ ticket: UUID) async {
    struct Wave: Decodable, Sendable { let wav: Data }
    guard let c = model.connection else {
      issue = "Connect to Bok first."
      return
    }
    if lines.isEmpty { lines = Self.sentences(text) }
    guard lines.indices.contains(first) else {
      issue = "There’s no text to read."
      return
    }
    player.start(at: first)
    do {
      for i in first..<lines.count {
        // Keep two upcoming passages ready without synthesising a long abandoned answer.
        while player.queued >= 3 || player.paused { try await Task.sleep(for: .milliseconds(80)) }
        try Task.checkCancellation()
        let data: Data
        if let saved = cache[i] {
          data = saved
        } else {
          let body = prefs.request(lines[i], language: readingLanguage)
          let wave: Wave = try await c.fetch(
            "voice/speak", method: "POST", json: JSONEncoder().encode(body))
          data = wave.wav
        }
        guard !Task.isCancelled, generation == ticket, c == model.connection, phase != .background,
          model.liveVoice == nil
        else { return }
        guard let clip = VoiceClip(wav: data) else { throw Failure("Invalid audio.") }
        if cache.count < 12 { cache[i] = data }
        try player.append(clip, final: i == lines.count - 1)
      }
    } catch {
      guard !Task.isCancelled, generation == ticket else { return }
      while player.queued > 0 && !Task.isCancelled && generation == ticket {
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      }
      guard !Task.isCancelled, generation == ticket else { return }
      first = player.current
      player.stop()
      issue = "Couldn’t play this line. Check the Studio connection and try again."
    }
  }

  private static func sentences(_ text: String) -> [String] {
    let tokenizer = NLTokenizer(unit: .sentence)
    tokenizer.string = text
    var result: [String] = []
    tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
      var remaining = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
      while !remaining.isEmpty {
        var part = remaining.prefix(148)
        if part.count < remaining.count {
          let clause = part.lastIndex(where: { ",;:—".contains($0) })
          if let clause, part.distance(from: part.startIndex, to: clause) > 65 {
            part = part[...clause]
          } else if let boundary = part.lastIndex(where: \.isWhitespace) {
            part = part[..<boundary]
          }
        }
        if let previous = result.last, previous.count + part.count < 130 {
          result[result.count - 1] = previous + " " + part
        } else {
          result.append(String(part))
        }
        remaining = remaining.dropFirst(part.count).trimmingCharacters(in: .whitespacesAndNewlines)
      }
      return true
    }
    return result
  }
}

struct HearPhrase: View {
  @Environment(Session.self) private var m
  let label: String
  let text: String
  var language = "English"
  @State private var presented = false

  var body: some View {
    Button {
      presented = true
    } label: {
      Label(label, systemImage: "speaker.wave.2").font(TypeStyle.detail)
    }.frame(minHeight: Measure.hit).disabled(m.liveVoice != nil)
      .sheet(isPresented: $presented) {
        StudioReader(text: text, onClose: { presented = false }, language: language)
          .padding().presentationDetents([.medium, .large])
      }
  }
}

struct SayAnswer: View {
  @Environment(Session.self) private var m
  @Binding var text: String
  @State private var open = false
  @State private var sample: Data?
  @State private var replay: AVAudioPlayer?
  @State private var failed = false
  @Environment(\.scenePhase) private var phase

  var body: some View {
    HStack(spacing: Measure.gutter) {
      Button {
        stop()
        open = true
      } label: {
        Label("Say it aloud", systemImage: "mic").font(TypeStyle.detail)
      }
      if let sample {
        Button {
          if replay != nil {
            stop()
            return
          }
          do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .spokenAudio)
            try audio.setActive(true)
            let line = try AVAudioPlayer(data: sample)
            replay = line
            failed = !line.play()
          } catch {
            failed = true
            stop()
          }
        } label: {
          Label(
            replay == nil ? "Hear my attempt" : "Stop",
            systemImage: replay == nil ? "waveform" : "stop.fill"
          )
          .font(TypeStyle.detail)
        }
      }
    }.frame(minHeight: Measure.hit).disabled(m.liveVoice != nil)
      .task(id: replay != nil) {
        guard let active = replay else { return }
        while active.isPlaying {
          do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        }
        if active === replay { stop() }
      }
      .onDisappear {
        stop()
        sample = nil
      }
      .onChange(of: m.liveVoice != nil) { _, live in if live { stop() } }
      .onChange(of: phase) {
        if phase == .background {
          stop()
          sample = nil
        }
      }
      .alert("Couldn’t play the recording", isPresented: $failed) { Button("OK") {} }
      .sheet(isPresented: $open) {
        VStack(alignment: .leading, spacing: Measure.content) {
          Text("Speak your answer").font(TypeStyle.readingTitle)
          StudioCapture(
            onFinish: accept, onEdit: accept, onCancel: { open = false },
            onPracticeSample: { sample = Self.wav($0) })
          Text(
            "Finish puts the transcript in your answer. Correct any misheard words before you check it."
          ).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
        }.padding().presentationDetents([.medium, .large])
      }
  }

  private func stop() {
    guard let replay else { return }
    replay.stop()
    self.replay = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  // Short attempts can be heard before submitting. The clip stays in memory for this question.
  private static func wav(_ pcm: Data) -> Data {
    var result = Data("RIFF".utf8)
    func put<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { result.append(contentsOf: $0) }
    }
    put(UInt32(36 + pcm.count))
    result.append(Data("WAVEfmt ".utf8))
    put(UInt32(16))
    put(UInt16(1))
    put(UInt16(1))
    put(UInt32(16_000))
    put(UInt32(32_000))
    put(UInt16(2))
    put(UInt16(16))
    result.append(Data("data".utf8))
    put(UInt32(pcm.count))
    result.append(pcm)
    return result
  }

  private func accept(_ answer: String) {
    text = [text.trimmingCharacters(in: .whitespacesAndNewlines), answer].filter { !$0.isEmpty }
      .joined(separator: " ")
    open = false
  }
}
