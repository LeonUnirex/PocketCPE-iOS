import Foundation
import AVFoundation
@preconcurrency import WebRTC

/// Native WebRTC only. No STUN/TURN servers or plaintext media endpoints.
final class RTCVoiceTransport: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, @unchecked Sendable {
    private static let audioQueue = DispatchQueue(label: "dev.pocketcpe.webrtc-audio", qos: .userInitiated)
    private static let manualAudioBootstrap: Void = {
        let audio = RTCAudioSession.sharedInstance(); audio.useManualAudio = true; audio.isAudioEnabled = false
    }()
    private let factory: RTCPeerConnectionFactory
    private var peer: RTCPeerConnection!
    private var control: RTCDataChannel?
    private var microphone: RTCAudioTrack!
    private let lock = NSLock()
    private var stopped = false
    var onConnection: (@Sendable (String) -> Void)?
    var onStatus: (@Sendable ([String: Any]) -> Void)?
    override init() {
        _ = Self.manualAudioBootstrap
        factory = RTCPeerConnectionFactory()
        super.init()
        let config = RTCConfiguration(); config.sdpSemantics = .unifiedPlan; config.iceServers = []
        config.bundlePolicy = .maxBundle; config.rtcpMuxPolicy = .require; config.tcpCandidatePolicy = .disabled
        peer = factory.peerConnection(with: config, constraints: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil), delegate: self)
        let source = factory.audioSource(with: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil))
        microphone = factory.audioTrack(with: source, trackId: "call-uplink"); microphone.isEnabled = false
        _ = peer.add(microphone, streamIds: ["pocketcpe"])
        let dc = RTCDataChannelConfiguration(); dc.isOrdered = true
        control = peer.dataChannel(forLabel: "pocketcpe-control", configuration: dc); control?.delegate = self
    }
    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func offer() async throws -> String {
        let value: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
            peer.offer(for: RTCMediaConstraints(mandatoryConstraints: ["OfferToReceiveAudio": "true"], optionalConstraints: nil)) { sdp, error in
                if let error { continuation.resume(throwing: error) } else if let sdp { continuation.resume(returning: sdp) } else { continuation.resume(throwing: GatewayError.message("无法建立音频协商。")) }
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peer.setLocalDescription(value) { error in if let error { continuation.resume(throwing: error) } else { continuation.resume() } }
        }
        for _ in 0..<80 {
            if isStopped || Task.isCancelled { throw CancellationError() }
            if peer.iceGatheringState == .complete { return peer.localDescription?.sdp ?? value.sdp }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw GatewayError.message("局域网音频地址协商超时。")
    }
    func answer(_ sdp: String) async throws {
        guard !isStopped else { throw CancellationError() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peer.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp)) { error in if let error { continuation.resume(throwing: error) } else { continuation.resume() } }
        }
    }
    /// Configure before asking CallKit to activate; never enable the AudioUnit
    /// while holding RTCAudioSession's non-reentrant configuration mutex.
    func prepareAudio() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            Self.audioQueue.async { [self] in
                guard !isStopped else { continuation.resume(throwing: CancellationError()); return }
                let audio = RTCAudioSession.sharedInstance(); audio.lockForConfiguration()
                do {
                    try audio.setCategory(.playAndRecord, with: [.allowBluetooth])
                    try audio.setMode(.voiceChat)
                    audio.unlockForConfiguration()
                    continuation.resume()
                } catch { audio.unlockForConfiguration(); continuation.resume(throwing: error) }
            }
        }
    }
    func enableAudio(activatedSession: AVAudioSession?, completion: @escaping @Sendable (Error?) -> Void) {
        Self.audioQueue.async { [self] in
            guard !isStopped else { completion(CancellationError()); return }
            do {
                if let session = activatedSession { RTCAudioSession.sharedInstance().audioSessionDidActivate(session) }
                else { try AVAudioSession.sharedInstance().setActive(true) }
                guard !isStopped else { completion(CancellationError()); return }
                // Enabling calls WebRTC's AudioDevice delegates synchronously.
                // The configuration mutex must already be unlocked here.
                RTCAudioSession.sharedInstance().isAudioEnabled = true
                microphone.isEnabled = true
                completion(nil)
            } catch { completion(error) }
        }
    }
    static func deactivate(_ session: AVAudioSession) {
        Self.audioQueue.async {
            RTCAudioSession.sharedInstance().audioSessionDidDeactivate(session)
            RTCAudioSession.sharedInstance().isAudioEnabled = false
        }
    }
    func setMuted(_ value: Bool) { Self.audioQueue.async { [self] in guard !isStopped else { return }; microphone.isEnabled = !value } }
    func close(deactivateInApp: Bool = false) {
        lock.lock(); if stopped { lock.unlock(); return }; stopped = true; lock.unlock()
        onConnection = nil; onStatus = nil
        // AudioUnit stop/PeerConnection close can wait for worker threads.
        // Keep them off the UI actor and serialized with activation.
        Self.audioQueue.async { [self] in
            microphone.isEnabled = false; RTCAudioSession.sharedInstance().isAudioEnabled = false
            control?.close(); peer.close()
            if deactivateInApp { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        }
    }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) { dataChannel.delegate = self }
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        onConnection?(newState == .connected ? "connected" : newState == .failed || newState == .closed ? "closed" : newState == .disconnected ? "disconnected" : "connecting")
    }
    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {}
    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary, buffer.data.count <= 4096, let row = try? JSONSerialization.jsonObject(with: buffer.data) as? [String: Any] else { return }
        onStatus?(row)
    }
}
