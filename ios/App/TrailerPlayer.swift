import ParallaxLogic
import SwiftUI
import WebKit

struct TrailerArtwork: View {
  let title: String
  let images: [DiscoveryDetails.Reference]
  let trailer: String?
  let source: String?
  @State private var current: URL?
  @State private var state = Playback.cover
  @Environment(\.scenePhase) private var phase
  @Environment(\.accessibilityReduceMotion) private var reduce
  private var photos: [AnswerMedia] { DiscoveryDetails.photos(images) }

  var body: some View {
    if let clip = TrailerLink(trailer) {
      VStack(spacing: Measure.tight) {
        if state == .cover || state == .failed {
          if photos.isEmpty {
            Button("Watch trailer", systemImage: "play.fill", action: play)
              .frame(minHeight: Measure.hit)
          } else {
            gallery.overlay {
              Button(action: play) {
                Image(systemName: "play.fill").font(.title2).padding(.leading, 3)
                  .foregroundStyle(.white).frame(width: 58, height: 58)
                  .background(.black.opacity(0.68), in: Circle())
                  .overlay(Circle().strokeBorder(.white.opacity(0.42), lineWidth: 1))
                  .contentShape(Circle())
              }.buttonStyle(.plain).accessibilityLabel("Play trailer for " + title)
                .accessibilityIdentifier("Play trailer")
                .accessibilityHint("Plays here using YouTube")
                .accessibilitySortPriority(1)
            }
          }
        } else {
          Color.black.aspectRatio(16.0 / 9, contentMode: .fit).frame(minHeight: 200)
            .overlay {
              YouTubePlayer(clip: clip, state: $state)
            }
            .task(id: state) {
              guard state == .loading else { return }
              try? await Task.sleep(for: .seconds(16))
              if !Task.isCancelled && state == .loading { state = .failed }
            }
        }
        if state != .cover {
          HStack(spacing: Measure.inset) {
            Button("Close trailer", systemImage: "xmark") { state = .cover }
              .labelStyle(.iconOnly).frame(minWidth: Measure.hit, minHeight: Measure.hit)
            if state == .loading {
              ProgressView().accessibilityLabel("Loading trailer")
            } else if state == .failed {
              Text("Can’t play here").font(TypeStyle.detail).foregroundStyle(Ink.secondary)
                .accessibilityIdentifier("Trailer unavailable")
            }
            Spacer(minLength: 0)
            Link(destination: clip.url) {
              Label("YouTube", systemImage: "arrow.up.right").font(TypeStyle.filter)
                .frame(minHeight: Measure.hit)
            }.accessibilityLabel("Open trailer on YouTube")
          }.accessibilityElement(children: .contain)
            .accessibilityIdentifier("Trailer controls")
            .accessibilityValue(state.rawValue)
        }
      }
      .onChange(of: phase) { _, phase in
        if phase == .background { state = .cover }
      }
      .onDisappear { state = .cover }
    } else {
      if !photos.isEmpty { gallery }
      if let trailer, let url = URL(string: trailer), AnswerMedia.canEmbed(url) {
        Link(destination: url) {
          Label("Watch trailer", systemImage: "play.fill").font(TypeStyle.filter)
            .frame(minHeight: Measure.hit)
        }.accessibilityHint(url.host ?? "")
      }
    }
  }

  private var gallery: some View {
    DiscoveryGallery(photos: photos, credits: images, source: source,
      current: $current, identifier: "Artwork", showExpand: TrailerLink(trailer) != nil)
  }

  private func play() {
    withAnimation(reduce ? nil : .easeOut(duration: 0.16)) { state = .loading }
  }
}

private enum Playback: String { case cover, loading, ready, playing, paused, failed }

/// The player is instantiated only on a play tap. Use a nonpersistent store
/// and the app's identifier as the embed origin. No article URL or context.
private struct YouTubePlayer: UIViewRepresentable {
  let clip: TrailerLink
  @Binding var state: Playback

  func makeCoordinator() -> Coordinator { Coordinator(state: $state) }

  func makeUIView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.allowsInlineMediaPlayback = true
    configuration.mediaTypesRequiringUserActionForPlayback = []
    configuration.userContentController.add(context.coordinator, name: "playerState")
    let view = WKWebView(frame: .zero, configuration: configuration)
    view.navigationDelegate = context.coordinator
    view.scrollView.isScrollEnabled = false
    view.isOpaque = false
    view.backgroundColor = .black
    guard let bundle = Bundle.main.bundleIdentifier?.lowercased(),
      let origin = URL(string: "https://" + bundle)
    else { return view }
    let html = """
      <!doctype html><html><head>
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <meta name="referrer" content="strict-origin-when-cross-origin">
      <style>html,body,#player{background:black;margin:0;width:100%;height:100%;border:0}</style>
      </head><body><div id="player"></div>
      <script>
      function report(value) { window.webkit.messageHandlers.playerState.postMessage(value) }
      function onYouTubeIframeAPIReady() {
        new YT.Player("player", {
          width:"100%", height:"100%", videoId:"\(clip.id)",
          host:"https://www.youtube-nocookie.com",
          playerVars:{playsinline:1,origin:"\(origin.absoluteString)",controls:1,fs:1,rel:0},
          events:{
            onReady:function(e){report("ready"); e.target.playVideo()},
            onStateChange:function(e){
              if (e.data===1) report("playing")
              if (e.data===2 || e.data===0) report("paused")
            },
            onAutoplayBlocked:function(){report("ready")},
            onError:function(){report("failed")}
          }
        })
      }
      </script>
      <script src="https://www.youtube.com/iframe_api" onerror="report('failed')"></script>
      </body></html>
      """
    view.loadHTMLString(html, baseURL: origin)
    return view
  }

  func updateUIView(_ uiView: WKWebView, context: Context) {}

  static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
    coordinator.active = false
    view.configuration.userContentController.removeScriptMessageHandler(forName: "playerState")
    view.navigationDelegate = nil
    view.stopLoading()
    view.pauseAllMediaPlayback()
  }

  @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var active = true
    let state: Binding<Playback>
    init(state: Binding<Playback>) { self.state = state }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
      guard active, message.frameInfo.isMainFrame, let value = message.body as? String,
        let next = Playback(rawValue: value), next != .cover, next != .loading else { return }
      state.wrappedValue = next
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
      if action.targetFrame?.isMainFrame == true, action.navigationType == .linkActivated {
        decisionHandler(.cancel)
        if let url = action.request.url, AnswerMedia.canEmbed(url) { UIApplication.shared.open(url) }
      } else {
        decisionHandler(.allow)
      }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { fail() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error) { fail() }
    private func fail() {
      if active { state.wrappedValue = .failed }
    }
  }
}
