import AVFAudio
@preconcurrency import CallKit
import Foundation
@preconcurrency import WebRTC

/// CallKit owns audio activation. The call belongs to the session, never to a screen.
@MainActor final class CallAudio: NSObject, @preconcurrency CXProviderDelegate {
  static let shared = CallAudio()
  private let provider: CXProvider
  private let controller = CXCallController()
  private weak var call: VoiceCall?
  private let audio = RTCAudioSession.sharedInstance()
  private var active = false

  private override init() {
    let config = CXProviderConfiguration()
    config.supportedHandleTypes = [.generic]
    config.maximumCallsPerCallGroup = 1
    config.maximumCallGroups = 1
    config.includesCallsInRecents = false
    provider = CXProvider(configuration: config)
    super.init()
    provider.setDelegate(self, queue: .main)
    audio.useManualAudio = true
    audio.isAudioEnabled = false
    NotificationCenter.default.addObserver(
      self, selector: #selector(routeChanged(_:)),
      name: AVAudioSession.routeChangeNotification, object: nil)
  }

  func start(_ target: VoiceCall) {
    guard call == nil else {
      target.stop("Another voice call is active.")
      return
    }
    call = target
    let handle = CXHandle(type: .generic, value: "Bok")
    request(CXStartCallAction(call: target.id, handle: handle), for: target)
  }

  func mute(_ target: VoiceCall) {
    guard call === target, target.connected else { return }
    // Silence the track immediately even if CallKit takes time to acknowledge.
    let shouldMute = !target.muted
    if shouldMute { target.setMuted(true) }
    request(CXSetMutedCallAction(call: target.id, muted: shouldMute), for: target)
  }

  @objc private nonisolated func routeChanged(_ notification: Notification) {
    let info = notification.userInfo
    let reason = info?[AVAudioSessionRouteChangeReasonKey] as? UInt
    let previous = info?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
    let removed = reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
      && previous?.outputs.contains(where: {
        $0.portType != .builtInReceiver && $0.portType != .builtInSpeaker
      }) == true
    Task { @MainActor in
      if removed, let call = self.call {
        // Do not resume a private conversation on the phone's speaker.
        self.audio.isAudioEnabled = false
        call.pauseAudio(true)
      }
      self.updateSpeaker()
    }
  }

  private var usingSpeaker: Bool {
    audio.currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
  }

  private func updateSpeaker() {
    guard let call else { return }
    let port = active ? audio.currentRoute.outputs.first : nil
    #if DEBUG
      if let port { call.lastOutput = port.portType.rawValue }
    #endif
    call.speaker = active ? usingSpeaker : nil
    call.outputName = port?.portName
    call.externalOutput = port.map {
      $0.portType != .builtInReceiver && $0.portType != .builtInSpeaker
    } ?? false
  }

  func toggleSpeaker(_ target: VoiceCall) throws {
    guard call === target, active, target.connected else { return }
    if target.audioPaused {
      target.pauseAudio(false)
      audio.isAudioEnabled = true
      return
    }
    audio.lockForConfiguration()
    defer { audio.unlockForConfiguration() }
    try audio.overrideOutputAudioPort(usingSpeaker ? .none : .speaker)
    updateSpeaker()
  }

  func end(_ target: VoiceCall) {
    guard call === target else {
      target.stop()
      return
    }
    target.beginEnding()
    audio.isAudioEnabled = false
    request(CXEndCallAction(call: target.id), for: target)
  }

  private func request(_ action: CXCallAction, for target: VoiceCall) {
    controller.request(CXTransaction(action: action)) { @Sendable [weak target] error in
      if error != nil {
        Task { @MainActor in target?.stop("iPhone couldn’t complete the call request.") }
      }
    }
  }

  func connected(_ target: VoiceCall) {
    guard call === target else { return }
    provider.reportOutgoingCall(with: target.id, connectedAt: Date())
  }

  func finished(_ target: VoiceCall, failed: Bool) {
    guard call === target else { return }
    call = nil
    audio.isAudioEnabled = false
    provider.reportCall(with: target.id, endedAt: Date(), reason: failed ? .failed : .remoteEnded)
  }

  func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
    guard let call, call.id == action.callUUID else {
      action.fail()
      return
    }
    do {
      try AVAudioSession.sharedInstance().setCategory(
        .playAndRecord, mode: .voiceChat,
        options: [.allowBluetoothHFP])
    } catch {
      action.fail()
      call.stop("Couldn’t set up call audio.")
      return
    }
    let update = CXCallUpdate()
    update.localizedCallerName = "Bok"
    update.remoteHandle = action.handle
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false
    update.supportsDTMF = false
    provider.reportCall(with: call.id, updated: update)
    provider.reportOutgoingCall(with: call.id, startedConnectingAt: Date())
    call.beginConnection()
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    guard let call, call.id == action.callUUID else {
      action.fail()
      return
    }
    call.setMuted(action.isMuted)
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    guard let call, call.id == action.callUUID else {
      action.fail()
      return
    }
    self.call = nil
    audio.isAudioEnabled = false
    call.stop(source: "CallKit end action")
    action.fulfill()
  }

  func provider(_ provider: CXProvider, didActivate session: AVAudioSession) {
    audio.audioSessionDidActivate(session)
    active = true
    audio.isAudioEnabled = call?.allowsAudio == true
    updateSpeaker()
  }

  func provider(_ provider: CXProvider, didDeactivate session: AVAudioSession) {
    audio.isAudioEnabled = false
    if active { audio.audioSessionDidDeactivate(session) }
    active = false
    updateSpeaker()
  }

  func providerDidReset(_ provider: CXProvider) {
    let previous = call
    call = nil
    self.provider(provider, didDeactivate: .sharedInstance())
    previous?.stop(source: "CallKit reset")
  }

  func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
    if let action = action as? CXCallAction, call?.id == action.callUUID {
      call?.stop("The call request timed out.")
    }
  }
}

/// WebRTC sends the microphone track directly to the Codex call. Only SDP goes to Bok.
@MainActor final class VoicePeer: NSObject, RTCDataChannelDelegate {
  private static let factory: RTCPeerConnectionFactory = {
    RTCInitializeSSL()
    return RTCPeerConnectionFactory()
  }()
  private let peer: RTCPeerConnection
  private let events: RTCDataChannel
  private let mic: RTCAudioTrack
  private weak var call: VoiceCall?

  init(call: VoiceCall) throws {
    let factory = Self.factory
    let config = RTCConfiguration()
    config.sdpSemantics = .unifiedPlan
    let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    guard let peer = factory.peerConnection(with: config, constraints: constraints, delegate: nil),
      let channel = peer.dataChannel(
        forLabel: "oai-events", configuration: RTCDataChannelConfiguration())
    else { throw Failure("Couldn’t create the voice connection.") }
    self.call = call
    self.peer = peer
    events = channel
    mic = factory.audioTrack(withTrackId: "microphone")
    super.init()
    mic.isEnabled = !call.muted
    guard peer.add(mic, streamIds: ["bok"]) != nil else {
      throw Failure("Couldn’t connect the microphone.")
    }
    events.delegate = self
  }

  func offer() async throws -> String {
    try await peer.setLocalDescription()
    guard let sdp = peer.localDescription?.sdp else { throw Failure("Couldn’t start voice.") }
    return sdp
  }

  func answer(_ sdp: String) async throws {
    try await peer.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp))
  }

  func mute(_ value: Bool) { mic.isEnabled = !value }

  func close() {
    call = nil
    mic.isEnabled = false
    events.delegate = nil
    events.close()
    peer.close()
  }

  nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
    let state = dataChannel.readyState
    Task { @MainActor [weak self] in
      if state == .open { self?.call?.didConnect() }
      if state == .closed, let call = self?.call {
        call.stop(call.connected ? "Voice connection lost." : nil, source: "WebRTC channel closed")
      }
    }
  }

  nonisolated func dataChannel(
    _ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer
  ) {}

  var connectionState: RTCPeerConnectionState { peer.connectionState }
}
