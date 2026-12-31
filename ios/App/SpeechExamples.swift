import AVFoundation
import ParallaxLogic
import SwiftUI

/// No playback or third-party request until a deliberate tap. No shared cookies,
/// owner credentials, article URL or private text accompany a published sample.
struct SpeechExamples: View {
  let samples: [ProfileEntry]
  var compact = false
  @Environment(\.scenePhase) private var phase
  @State private var current: URL?
  @State private var failed: URL?
  @State private var player: AVAudioPlayer?

  var body: some View {
    VStack(alignment: .leading, spacing: Measure.inset) {
      ForEach(samples.indices, id: \.self) { i in
        let item = samples[i]
        if let url = item.sample {
          let active = url == current
          let label = active ? "Stop sample" : failed == url ? "Retry sample" : "Play sample"
          HStack(alignment: .top, spacing: Measure.content) {
            Button {
              stop()
              failed = nil
              if !active { current = url }
            } label: {
              Group {
                if active && player == nil { ProgressView() }
                else { Image(systemName: active ? "stop.fill" : "play.fill") }
              }.frame(width: 48, height: 48).background(Ink.Data.water.opacity(0.15), in: Circle())
            }.accessibilityLabel(label + " \(i + 1), " + item.title)
              .accessibilityIdentifier(label)
            VStack(alignment: .leading, spacing: Measure.tight) {
              Text(verbatim: item.title).font(compact ? TypeStyle.detail : TypeStyle.headline)
                .frame(minHeight: compact ? 48 : nil, alignment: .leading)
              if !compact { Text(verbatim: item.detail).font(TypeStyle.detail).foregroundStyle(Ink.secondary) }
              if failed == url {
                Text("Sample unavailable").font(TypeStyle.detail)
                ReaderLink(title: "Open publisher’s page", raw: item.url)
              }
            }
          }
        }
      }
    }
    .padding(.vertical, Measure.gap)
    .task(id: current) {
      guard let url = current else { return }
      do {
        let audio = try await Self.recording(url)
        try Task.checkCancellation()
        guard phase == .active && current == url else { return }
        let clip = try AVAudioPlayer(data: audio)
        guard clip.duration > 0, clip.duration <= 180, clip.play() else {
          throw URLError(.cannotDecodeContentData)
        }
        player = clip
        while clip.isPlaying { try await Task.sleep(for: .milliseconds(150)) }
        if current == url && player === clip { stop() }
      } catch {
        if !Task.isCancelled && current == url { failed = url; stop() }
      }
    }
    .onChange(of: phase) { _, value in if value != .active { stop() } }
    .onDisappear { stop() }
  }

  private func stop() {
    player?.stop()
    player = nil
    current = nil
  }

  nonisolated private static func recording(_ url: URL) async throws -> Data {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForResource = 20
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let limit = 8 * 1024 * 1024
    let (file, response) = try await session.download(from: url, delegate: PhotoRequest(maximumBytes: limit))
    defer { try? FileManager.default.removeItem(at: file) }
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
      let mime = http.mimeType, mime.hasPrefix("audio/") || mime == "application/octet-stream",
      let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= limit
    else { throw URLError(.badServerResponse) }
    return try Data(contentsOf: file)
  }
}
