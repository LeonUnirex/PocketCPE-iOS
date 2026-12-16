import Foundation
import SwiftUI
import AVFoundation
@preconcurrency import WebRTC

@MainActor final class CallVoiceModel: ObservableObject {
    static let shared = CallVoiceModel()
    @Published private(set) var state = "idle"
    @Published private(set) var notice = ""
    @Published private(set) var callID: String?
    @Published private(set) var currentCall: CellularCall?
    @Published private(set) var downPackets = 0
    @Published private(set) var upPackets = 0
    @Published private(set) var nativeRoute = ""
    @Published private(set) var nativePhase = ""
    @Published private(set) var muted = false
    @Published private(set) var speaker = false
    @Published var showCallScreen = false
    @Published var useIPhoneForNextCall = false
    @AppStorage("pocketcpe.voice.end-on-loss") var endOnDisconnect = false
    weak var gateway: GatewayModel?
    private var peer: RTCVoiceTransport?
    private var sessionID = ""
    private var gatewayIdentity = ""
    private var statusTask: Task<Void, Never>?
    private var generation = UUID()
    private var callKitAudioActive = false
    private var startingSystemUI = false
    private var pendingDial: String?
    private init() {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "pocketcpe.voice.retain-call-on-error-072") {
            endOnDisconnect = false
            defaults.set(true, forKey: "pocketcpe.voice.retain-call-on-error-072")
        }
    }
    var active: Bool { ["requesting_permission", "negotiating", "opening_audio", "streaming"].contains(state) }
    var connected: Bool { state == "streaming" }
    func setupNotice(_ text: String) { notice = text }
    func armOutgoing(actionID: String?) { pendingDial = useIPhoneForNextCall ? actionID : nil }
    func observe(_ calls: [CellularCall], gateway: GatewayModel) {
        if let action = pendingDial, let call = calls.first(where: { $0.originActionID == action && $0.state == "active" }) { pendingDial = nil; Task { await connect(call, gateway: gateway) } }
        if let id = callID, !calls.contains(where: { $0.id == id && ["active", "holding"].contains($0.state) }), state != "idle" { Task { await stop(reason: "通话已结束或状态已变化。", systemEnded: true) } }
    }
    func connect(_ call: CellularCall, gateway g: GatewayModel) async {
        guard !active else { return }
        guard g.online, g.permissions.contains("calls.audio"), g.permissions.contains("calls.control"), !call.protected, !call.ownedByOther, call.state == "active" else { notice = "请先在小米启用实验音频，并为此 iPhone 授予通话音频权限。"; return }
        let expected = UUID(), expectedGateway = g.fingerprint; generation = expected; state = "requesting_permission"
        let permission = await AVAudioApplication.requestRecordPermission()
        guard generation == expected else { return }
        guard permission, g.online, g.fingerprint == expectedGateway else { state = "idle"; notice = permission ? "网关连接已改变，请重新选择当前通话。" : "需要麦克风权限，才能把你的声音传给对方。"; return }
         gateway = g; gatewayIdentity = g.fingerprint; callID = call.id
        currentCall = call; state = "negotiating"; notice = "正在连接通话音频…"; downPackets = 0; upPackets = 0; muted = false; startingSystemUI = false
        let transport = RTCVoiceTransport(); peer = transport
        transport.onStatus = { [weak self] row in Task { @MainActor in await self?.accept(row, generation: expected, call: call) } }
        transport.onConnection = { [weak self] value in Task { @MainActor in
            guard let self, self.generation == expected else { return }
            if value == "closed" { await self.checkStatus(call: call, expected: expected) }
        } }
        do {
            let offer = try await transport.offer()
            guard generation == expected, g.fingerprint == gatewayIdentity else { throw CancellationError() }
            let reply = try await g.request("calls/audio/offer", body: ["call_id": call.id, "request_id": UUID().uuidString, "confirmed": true, "type": "offer", "sdp": offer, "end_on_disconnect": endOnDisconnect]) as? [String: Any] ?? [:]
            guard generation == expected, let id = reply["id"] as? String, let answer = reply["sdp"] as? String else { throw GatewayError.message("通话音频协商未完成。") }
            sessionID = id; try await transport.answer(answer)
            statusTask?.cancel(); statusTask = Task { [weak self] in
                for _ in 0..<8 { do { try await Task.sleep(for: .seconds(1)) } catch { return }; guard let self, self.generation == expected else { return }; await self.checkStatus(call: call, expected: expected); if self.connected { return } }
            }
        } catch { if generation == expected { await stop(reason: error.localizedDescription) } }
    }
    private func checkStatus(call: CellularCall, expected: UUID) async {
        guard generation == expected, let g = gateway, g.fingerprint == gatewayIdentity, !sessionID.isEmpty else { return }
        do { if let row = try await g.request("calls/audio/status") as? [String: Any] { await accept(row, generation: expected, call: call) } }
        catch { if generation == expected { await stop(reason: "音频连接中断。请检查小米实际通话状态，挂断结果不能仅凭 iPhone 判断。") } }
    }
    private func accept(_ row: [String: Any], generation expected: UUID, call: CellularCall) async {
        guard generation == expected else { return }
        if let value = row["down_packets"] as? NSNumber { downPackets = value.intValue }; if let value = row["up_packets"] as? NSNumber { upPackets = value.intValue }
        if let route = row["native_route"] as? String { nativeRoute = route }; if let phase = row["native_phase"] as? String { nativePhase = phase }
        let value = row["state"] as? String ?? "idle"
        if value == "streaming" {
            state = value; notice = "音频通道已连接；双方听音和小米麦克风隔离仍需实际验证。"
            if !startingSystemUI {
                startingSystemUI = true
                do { try await peer?.prepareAudio(); guard generation == expected, connected else { return }; SystemCallIntegration.shared.attach(call: call, voice: self) }
                catch { if generation == expected { await stop(reason: "iPhone 音频配置失败，通话仍可能在小米。", keepPhoneCall: true) } }
            }
        } else if value == "ended" || value == "failed" {
            await stop(reason: voiceError(row["error"] as? String ?? ""))
        } else if ["negotiating", "opening_audio"].contains(value) { state = value }
    }
    func activate(_ session: AVAudioSession) {
        guard connected, let transport = peer else { return }; callKitAudioActive = true
        let expected = generation
        transport.enableAudio(activatedSession: session) { [weak self] error in Task { @MainActor in
            guard let self, self.generation == expected else { return }
            if error != nil { await self.stop(reason: "iPhone 音频会话未能启动，请检查小米通话。", keepPhoneCall: true) }
        } }
    }
    func deactivate(_ session: AVAudioSession) { RTCVoiceTransport.deactivate(session); callKitAudioActive = false }
    func activateInApp() {
        guard connected, let transport = peer else { return }; let expected = generation
        transport.enableAudio(activatedSession: nil) { [weak self] error in Task { @MainActor in
            guard let self, self.generation == expected else { return }
            if error != nil { await self.stop(reason: "无法启动 iPhone 音频，请检查小米。", keepPhoneCall: true) }
            else { self.notice = "正在使用 App 内音频。" }
        } }
    }
    func setMuted(_ value: Bool) async -> Bool {
        guard let g = gateway, let id = callID else { return false }
        if value { peer?.setMuted(true) }
        do {
            let row = try await g.request("actions", body: ["kind": "call.mute", "parameters": ["call_id": id, "muted": value, "confirmed": true, "request_id": UUID().uuidString]]) as? [String: Any] ?? [:]
            guard row["state"] as? String == "command_submitted" else { notice = "小米静音状态未确认。"; return false }
            for _ in 0..<8 {
                let live = try await g.request("calls/live") as? [String: Any] ?? [:]
                if live["state"] as? String == "available", let rows = live["items"] as? [[String: Any]], rows.contains(where: { $0["id"] as? String == id && $0["muted"] as? Bool == value }) { muted = value; peer?.setMuted(value); return true }
                try await Task.sleep(for: .milliseconds(150))
            }
            notice = "小米静音结果尚未确认。"; return false
        } catch { notice = "静音结果未确认，请检查小米。"; return false }
    }
    func setSpeaker(_ value: Bool) {
        do { try AVAudioSession.sharedInstance().overrideOutputAudioPort(value ? .speaker : .none); speaker = value }
        catch { notice = "无法切换当前音频设备。" }
    }
    func hangup() async -> Bool {
        guard let g = gateway, let id = callID else { return false }
        do {
            let row = try await g.request("actions", body: ["kind": "call.hangup", "parameters": ["call_id": id, "confirmed": true, "request_id": UUID().uuidString]]) as? [String: Any] ?? [:]
            guard row["state"] as? String == "command_submitted" else { return false }
            for _ in 0..<12 {
                let live = try await g.request("calls/live") as? [String: Any] ?? [:]
                if live["state"] as? String == "available", let rows = live["items"] as? [[String: Any]], !rows.contains(where: { $0["id"] as? String == id && $0["state"] as? String != "disconnected" }) { await stop(reason: "小米通话已结束。", systemEnded: true); return true }
                try await Task.sleep(for: .milliseconds(150))
            }
            notice = "挂断指令已提交，尚未确认小米实际结果。"; return false
        } catch { notice = "挂断结果未确认，请检查小米。"; return false }
    }
    func stop(reason: String = "已转回小米音频。", systemEnded: Bool = false, keepPhoneCall: Bool = false) async {
        let g = gateway, id = sessionID, expected = generation
        if keepPhoneCall, let g, !id.isEmpty {
            do { _ = try await g.request("calls/audio/stop", body: ["id": id]) }
            catch { notice = "未能确认转回小米；音频保持连接，请检查网络。"; return }
        } else if systemEnded, let g, !id.isEmpty { _ = try? await g.request("calls/audio/stop", body: ["id": id]) }
        guard generation == expected else { return }
        generation = UUID(); statusTask?.cancel(); statusTask = nil
        peer?.close(deactivateInApp: !callKitAudioActive); peer = nil; state = "idle"; sessionID = ""; callID = nil; currentCall = nil; pendingDial = nil
        callKitAudioActive = false; notice = reason
        SystemCallIntegration.shared.endVoice(endedOnPhone: systemEnded)
    }
}