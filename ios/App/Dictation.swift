import AVFoundation
import Speech
import SwiftUI

/// A recording is confined to this sheet. Only the owner can move the words to the composer.
@MainActor @Observable private final class Dictation {
  private let engine = AVAudioEngine()
  private var task: SFSpeechRecognitionTask?
  private var tapped = false
  private var active = false
  var listening = false
  var words = ""
  var problem: String?

  func start() async {
    guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
      problem = "On-device dictation isn’t available for this language on this iPhone."
      return
    }
    let allowed = await AVAudioApplication.requestRecordPermission()
    guard !Task.isCancelled else { return }
    guard allowed else {
      problem = "Allow microphone access for Bok in Settings to dictate."
      return
    }
    let status = await withCheckedContinuation { continuation in
      // Speech calls back on a private queue. Only the awaiting task is main-actor isolated.
      SFSpeechRecognizer.requestAuthorization { @Sendable result in
        continuation.resume(returning: result)
      }
    }
    guard !Task.isCancelled else { return }
    guard status == .authorized else {
      problem = "Allow speech recognition for Bok in Settings to dictate."
      return
    }
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.record, mode: .measurement)
      try session.setActive(true)
      active = true
      let input = engine.inputNode
      let format = input.outputFormat(forBus: 0)
      guard format.sampleRate > 0 && format.channelCount > 0 else {
        problem = "No microphone input is available."
        stop()
        return
      }
      let request = SFSpeechAudioBufferRecognitionRequest()
      request.requiresOnDeviceRecognition = true
      request.shouldReportPartialResults = true
      request.addsPunctuation = true
      Self.capture(input, format, request)
      tapped = true
      try engine.start()
      listening = true
      task = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
        let text = result?.bestTranscription.formattedString
        let finished = result?.isFinal == true
        let failed = error != nil
        Task { @MainActor in
          guard let self, self.listening else { return }
          if let text { self.words = text }
          if failed { self.problem = "Dictation stopped. Check the text before using it." }
          if failed || finished { self.stop() }
        }
      }
    } catch {
      problem = "Couldn’t start recording. Check the microphone and try again."
      stop()
    }
  }

  // The audio callback runs on the engine's real-time thread.
  nonisolated private static func capture(
    _ input: AVAudioInputNode, _ format: AVAudioFormat, _ request: SFSpeechAudioBufferRecognitionRequest
  ) {
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      request.append(buffer)
    }
  }

  func stop() {
    listening = false
    if tapped {
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
      tapped = false
    }
    task?.cancel()
    task = nil
    if active {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      active = false
    }
  }
}

struct DictationSheet: View {
  let insert: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @State private var session = Dictation()

  var body: some View {
    NavigationStack {
      VStack(spacing: Measure.gutter) {
        if let problem = session.problem { Text(problem).foregroundStyle(Ink.warning) }
        ScrollView {
          Text(verbatim: session.words).frame(maxWidth: .infinity, alignment: .leading)
        }
        if session.listening {
          Button("Stop listening", systemImage: "stop.circle") { session.stop() }
        }
        Text("Transcribed on this iPhone. You can edit the text before sending.")
          .font(TypeStyle.detail).foregroundStyle(Ink.secondary)
      }
      .padding(Measure.gutter)
      .navigationTitle(session.listening ? "Listening…" : "Dictate")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Use text") {
            session.stop()
            insert(session.words)
            dismiss()
          }.disabled(session.words.isEmpty)
        }
      }
    }
    .presentationDetents([.medium, .large])
    .task { await session.start() }
    .onDisappear { session.stop() }
    .onChange(of: phase) { _, value in if value == .background { session.stop() } }
  }
}
