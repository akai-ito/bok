import AVFAudio
import NaturalLanguage
import SwiftUI

private struct VoiceChoice: View {
  @AppStorage("studioSpeaker") private var voice = "sohee"
  @AppStorage("studioTone") private var tone = "warm"

  var body: some View {
    Menu {
      Picker("Voice", selection: $voice) {
        ForEach(["sohee", "serena", "vivian", "ryan"], id: \.self) { name in
          Text(name.capitalized).tag(name)
        }
      }
      Picker("Tone", selection: $tone) {
        ForEach(["warm", "natural", "bright"], id: \.self) { name in
          Text(name.capitalized).tag(name)
        }
      }
    } label: {
      Label("\(voice.capitalized) · \(tone.capitalized)", systemImage: "waveform")
        .font(TypeStyle.detail).frame(minHeight: Measure.hit)
    }.accessibilityHint("Change the voice or tone. Replays this sentence.")
  }
}

struct StudioReader: View {
  let text: String
  let onClose: () -> Void
  let onTurn: (() -> Void)?
  var language = "English"
  @AppStorage("studioSpeaker") private var voice = "sohee"
  @AppStorage("studioTone") private var tone = "warm"
  @Environment(Session.self) private var model
  @Environment(\.scenePhase) private var phase
  @State private var player: AVAudioPlayer?
  @State private var index = 0
  @State private var lines: [String] = []
  @State private var paused = false
  @State private var finished = false
  @State private var waiting = true
  @State private var issue: String?
  @State private var generation = UUID()

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.inset) {
      HStack {
        VoiceChoice()
        Spacer()
        if waiting && !finished && !paused { LoadingMark().accessibilityLabel("Preparing audio") }
        if lines.count > 1 {
          Text("\(min(lines.count,index+1)) of \(lines.count)").font(TypeStyle.detail)
            .foregroundStyle(Ink.secondary)
        }
      }
      if let issue {
        Text(issue).font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      } else if lines.indices.contains(index) {
        ScrollView {
          Text(verbatim: lines[index]).lineSpacing(3).frame(
            maxWidth: .infinity, alignment: .leading)
        }.id(index).frame(maxHeight: 125)
      }
      HStack(spacing: Measure.gutter) {
        if finished || issue != nil {
          Button(issue == nil ? "Replay" : "Retry") {
            if finished { index = 0 }
            restart()
          }
        } else {
          Button(paused ? "Resume" : "Pause") {
            paused.toggle()
            if paused { player?.pause() } else { _ = player?.play() }
          }
        }
        Button(finished ? "Done" : "Stop") {
          stop()
          onClose()
        }
        Spacer()
        if let onTurn {
          Button("Your turn") {
            stop()
            onTurn()
          }.buttonStyle(.borderedProminent).tint(Ink.Data.water).foregroundStyle(Ink.canvas)
        }
      }.frame(minHeight: Measure.hit)
    }.padding(Measure.content).background(Ink.underlay, in: .rect(cornerRadius: 22))
      .tint(Ink.Data.water)
      .task(id: generation) { await read(generation) }
      .onChange(of: voice) { restart() }
      .onChange(of: tone) { restart() }
      .onChange(of: phase) {
        if phase == .background {
          stop()
          onClose()
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification))
    { _ in
      stop()
      onClose()
    }
      .onDisappear { stop() }
  }

  private func stop() {
    guard player != nil else { return }
    player?.stop()
    player = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  private func restart() {
    stop()
    finished = false
    paused = false
    issue = nil
    waiting = true
    generation = UUID()
  }

  private func read(_ ticket: UUID) async {
    struct Wave: Decodable, Sendable { let wav: Data }
    guard let c = model.connection else {
      waiting = false
      issue = "Connect to Bok first."
      return
    }
    if lines.isEmpty {
      let tokenizer = NLTokenizer(unit: .sentence)
      tokenizer.string = text
      tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
        var sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
        while !sentence.isEmpty {
          var part = sentence.prefix(260)
          if part.count < sentence.count, let boundary = part.lastIndex(where: \.isWhitespace) {
            part = part[..<boundary]
          }
          // Short headings and isolated expressions sound clearer with their context.
          if let prior = lines.last, prior.count < 35, prior.count + part.count < 260 {
            lines[lines.count - 1] = prior + " " + part
          } else {
            lines.append(String(part))
          }
          sentence = sentence.dropFirst(part.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return true
      }
    }
    guard !lines.isEmpty else {
      issue = "There’s no text to read."
      waiting = false
      return
    }
    let audio = AVAudioSession.sharedInstance()
    do {
      // Ask for the following line while the current one is playing.
      for i in index..<lines.count {
        let body = ["text": lines[i], "voice": voice, "tone": tone, "language": language]
        let wave: Wave = try await c.fetch(
          "voice/speak", method: "POST", json: JSONEncoder().encode(body))
        guard !Task.isCancelled, generation == ticket, c == model.connection else { return }
        let next = try AVAudioPlayer(data: wave.wav)
        while paused || player?.isPlaying == true {
          try await Task.sleep(for: .milliseconds(85))
        }
        try Task.checkCancellation()
        guard generation == ticket, c == model.connection, phase == .active else { return }
        try audio.setCategory(.playback, mode: .spokenAudio)
        try audio.setActive(true)
        player = next
        index = i
        waiting = false
        guard next.play() else { throw Failure("Playback unavailable.") }
      }
      while paused || player?.isPlaying == true { try await Task.sleep(for: .milliseconds(90)) }
      guard generation == ticket, !Task.isCancelled else { return }
      finished = true
      stop()
    } catch {
      guard !Task.isCancelled, generation == ticket else { return }
      stop()
      waiting = false
      issue = "Couldn’t play this line. Check the Studio connection and try again."
    }
  }
}

struct HearPhrase: View {
  let label: String
  let text: String
  var language = "English"
  @State private var presented = false

  var body: some View {
    Button {
      presented = true
    } label: {
      Label(label, systemImage: "speaker.wave.2").font(TypeStyle.detail)
    }.frame(minHeight: Measure.hit)
      .sheet(isPresented: $presented) {
        StudioReader(text: text, onClose: { presented = false }, onTurn: nil, language: language)
          .padding().presentationDetents([.medium, .large])
      }
  }
}

struct SayAnswer: View {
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
    }.frame(minHeight: Measure.hit)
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
