import SwiftUI
import CallKit
import Intents
import AVFoundation

// Framework integration only. No fake incoming calls, audio keepalive, VoIP push,
// or successful system call actions before a real gateway/audio backend exists.
@MainActor final class SystemCallIntegration: NSObject, ObservableObject, CXProviderDelegate {
    static let shared = SystemCallIntegration()
    @Published private(set) var notice = "系统号码入口已准备；通话音频为待实听验证的实验功能。"
    @AppStorage("pocketcpe.voice.system-incoming") var systemIncomingEnabled = false
    private weak var ringingGateway: GatewayModel?
    private weak var ringingPhone: CellularPhoneModel?
    private var ringingCall: CellularCall?
    private var answering = false
    private var ringTimeout: Task<Void, Never>?
    private let provider: CXProvider
    private let controller = CXCallController()
    private var nativeID: UUID?
    private var nativeCallID: String?
    private weak var voice: CallVoiceModel?
    private var connectedAt: Date?
    override init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = false; config.maximumCallGroups = 1; config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.phoneNumber]; config.includesCallsInRecents = false
        provider = CXProvider(configuration: config)
        super.init(); provider.setDelegate(self, queue: .main)
    }
    func prepare(number: String, gateway: GatewayModel) {
        guard let value = SystemDialEntry.number(number) else { notice = "号码无效，或属于应使用原厂电话的紧急号码。"; return }
        if let voice, voice.connected, let call = voice.currentCall, contactPhoneKey(call.number) == contactPhoneKey(value) { gateway.selectedTab = 3; voice.showCallScreen = true; return }
        gateway.requestedDialNumber = value; gateway.selectedTab = 3
        notice = "号码已填入拨号页，没有发起通话。"
    }
    func handle(_ url: URL, gateway: GatewayModel) -> Bool {
        guard url.scheme == "pocketcpe", url.host == "dial" else { return false }
        if let value = SystemDialEntry.number(from: url) { prepare(number: value, gateway: gateway) }
        else { notice = "电话入口中的号码无效；未发起任何通话。" }
        return true
    }
    func handle(_ activity: NSUserActivity, gateway: GatewayModel) {
        guard let intent = activity.interaction?.intent as? INStartCallIntent,
              let number = intent.contacts?.first?.personHandle?.value else { return }
        prepare(number: number, gateway: gateway)
    }
    func attach(call: CellularCall, voice: CallVoiceModel) {
        guard voice.connected, call.state == "active", !call.protected else { return }
        if nativeCallID == call.id { self.voice = voice; connectedAt = call.connected; return }
        if nativeID != nil { notice = "系统还有其他来电界面，当前音频留在 App 内。"; voice.activateInApp(); return }
        let uuid = UUID(); nativeID = uuid; nativeCallID = call.id; self.voice = voice; connectedAt = call.connected
        let action = CXStartCallAction(call: uuid, handle: CXHandle(type: .phoneNumber, value: call.number)); action.isVideo = false
        controller.request(CXTransaction(action: action)) { [weak self, weak voice] error in
            guard error != nil else { return }
            Task { @MainActor in self?.nativeID = nil; self?.nativeCallID = nil; self?.notice = "系统通话界面不可用，使用 App 内音频。"; voice?.activateInApp() }
        }
    }
    // Only an observed, authorized SIM call may create a system incoming call.
    // No PushKit/APNs wake is implied: discovery requires this App running.
    func observe(_ calls: [CellularCall], gateway: GatewayModel, phone: CellularPhoneModel) {
        if let ringing = ringingCall, let id = nativeID {
            guard !answering else { return }
            let current = calls.first { $0.id == ringing.id }
            if current == nil || current?.state != "ringing" || current?.protected == true || current?.ownedByOther == true {
                provider.reportCall(with: id, endedAt: Date(), reason: current?.state == "active" ? .answeredElsewhere : .remoteEnded)
                clearRinging(); nativeID = nil; nativeCallID = nil
            }
            return
        }
        guard nativeID == nil, !CallVoiceModel.shared.active, systemIncomingEnabled, gateway.foreground, gateway.online,
              gateway.permissions.contains("calls.audio"), gateway.permissions.contains("calls.control"),
              phone.audioAvailable, AVAudioApplication.shared.recordPermission == .granted,
              let call = calls.first(where: { $0.canAnswer && $0.incoming }) else { return }
        let id = UUID(); nativeID = id; nativeCallID = call.id; ringingCall = call; ringingGateway = gateway; ringingPhone = phone
        let update = CXCallUpdate(); update.remoteHandle = CXHandle(type: .phoneNumber, value: call.number)
        update.hasVideo = false; update.supportsDTMF = true; update.supportsHolding = false; update.supportsGrouping = false; update.supportsUngrouping = false
        provider.reportNewIncomingCall(with: id, update: update) { [weak self] error in
            Task { @MainActor in
                guard let self, self.nativeID == id else { return }
                if error != nil { self.notice = "系统来电界面不可用；请在 App 或小米处理来电。"; self.clearRinging(); self.nativeID = nil; self.nativeCallID = nil }
            }
        }
        ringTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(40)) } catch { return }
            guard let self, self.nativeID == id, self.ringingCall != nil, !self.answering else { return }
            self.provider.reportCall(with: id, endedAt: Date(), reason: .unanswered)
            self.clearRinging(); self.nativeID = nil; self.nativeCallID = nil
        }
    }
    private func clearRinging() { ringTimeout?.cancel(); ringTimeout = nil; ringingCall = nil; ringingGateway = nil; ringingPhone = nil; answering = false }
    func gatewayChanged() {
        if let id = nativeID, ringingCall != nil { provider.reportCall(with: id, endedAt: Date(), reason: .failed); clearRinging(); nativeID = nil; nativeCallID = nil }
    }
    private func submitIncoming(_ kind: String, call: CellularCall, gateway: GatewayModel) async -> Bool {
        guard gateway.permissions.contains("calls.control") else { return false }
        do {
            let result = try await gateway.request("actions", body: ["kind": kind, "parameters": ["call_id": call.id, "confirmed": true, "request_id": UUID().uuidString]]) as? [String: Any] ?? [:]
            guard result["state"] as? String == "command_submitted" else { return false }
            for _ in 0..<12 {
                let result = try await gateway.request("calls/live") as? [String: Any] ?? [:]
                if result["state"] as? String == "available", let rows = result["items"] as? [[String: Any]] {
                    let current = rows.compactMap(CellularCall.init).first { $0.id == call.id }
                    if kind == "call.answer" { if current?.state == "active" { return true } }
                    else if current == nil || current?.state == "disconnected" { return true }
                }
                try await Task.sleep(for: .milliseconds(150))
            }
        } catch { }
        notice = "小米通话结果未确认，请查看原厂电话；不会自动重试。"; return false
    }
    func endVoice(endedOnPhone: Bool) {
        clearRinging()
        if let id = nativeID { nativeID = nil; nativeCallID = nil; provider.reportCall(with: id, endedAt: Date(), reason: endedOnPhone ? .remoteEnded : .answeredElsewhere) }
        voice = nil
    }
    nonisolated func providerDidReset(_ provider: CXProvider) {
        Task { @MainActor in self.nativeID = nil; self.nativeCallID = nil; self.clearRinging(); await self.voice?.stop(reason: "系统重置了音频会话，请检查小米实际通话状态。") }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        Task { @MainActor in
            guard action.callUUID == self.nativeID, let voice = self.voice, voice.connected else { action.fail(); return }
            let update = CXCallUpdate(); update.remoteHandle = action.handle; update.hasVideo = false
            update.supportsDTMF = true; update.supportsHolding = false; update.supportsGrouping = false; update.supportsUngrouping = false
            self.provider.reportCall(with: action.callUUID, updated: update)
            action.fulfill(); self.provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: self.connectedAt ?? Date()); self.provider.reportOutgoingCall(with: action.callUUID, connectedAt: self.connectedAt ?? Date())
            self.notice = "系统通话界面已接管真实网关音频；灵动岛由 iOS 管理。"
        }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        Task { @MainActor in
            guard action.callUUID == self.nativeID, let call = self.ringingCall, let g = self.ringingGateway, let phone = self.ringingPhone else { action.fail(); return }
            guard !CallVoiceModel.shared.active else { action.fail(); return }
            self.answering = true; self.ringTimeout?.cancel()
            guard await self.submitIncoming("call.answer", call: call, gateway: g) else { action.fail(); self.gatewayChanged(); return }
            await phone.refresh(g)
            guard let active = phone.calls.first(where: { $0.id == call.id && $0.state == "active" }) else { action.fail(); self.gatewayChanged(); return }
            let voice = CallVoiceModel.shared; self.voice = voice
            await voice.connect(active, gateway: g)
            for _ in 0..<80 {
                if action.callUUID != self.nativeID { action.fail(); return }
                if voice.connected, voice.callID == call.id { self.clearRinging(); action.fulfill(); self.notice = "已接入真实小米通话音频；双方声音仍需实听确认。"; return }
                if !voice.active { break }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
            }
            action.fail(); self.notice = "来电已在小米接通，iPhone 音频未就绪，请检查小米。"; await voice.stop(reason: self.notice, keepPhoneCall: true); self.gatewayChanged()
        }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        Task { @MainActor in
            guard action.callUUID == self.nativeID else { action.fail(); return }
            if let call = self.ringingCall, let g = self.ringingGateway {
                let live = try? await g.request("calls/live") as? [String: Any]
                guard live?["state"] as? String == "available", let rows = live?["items"] as? [[String: Any]], let current = rows.compactMap(CellularCall.init).first(where: { $0.id == call.id }) else { action.fail(); return }
                let done = await self.submitIncoming(current.state == "ringing" ? "call.reject" : "call.hangup", call: current, gateway: g)
                if done { action.fulfill(); self.clearRinging(); self.nativeID = nil; self.nativeCallID = nil } else { action.fail() }; return
            }
            guard let voice = self.voice else { action.fail(); return }
            if await voice.hangup() { action.fulfill() } else { action.fail() }
        }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        Task { @MainActor in guard action.callUUID == self.nativeID, let voice = self.voice else { action.fail(); return }; if await voice.setMuted(action.isMuted) { action.fulfill() } else { action.fail() } }
    }
    nonisolated func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        Task { @MainActor in
            guard action.callUUID == self.nativeID, let voice = self.voice, let g = voice.gateway, let id = voice.callID else { action.fail(); return }
            do { for tone in action.digits { guard "0123456789*#".contains(tone) else { action.fail(); return }; let row = try await g.request("actions", body: ["kind": "call.dtmf", "parameters": ["call_id": id, "tone": String(tone), "confirmed": true, "request_id": UUID().uuidString]]) as? [String: Any] ?? [:]; guard row["state"] as? String == "command_submitted" else { action.fail(); return }; try await Task.sleep(for: .milliseconds(180)) }; action.fulfill() } catch { action.fail() }
        }
    }
    nonisolated func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        Task { @MainActor in
            guard let callAction = action as? CXCallAction, callAction.callUUID == self.nativeID else { return }
            self.notice = "系统操作已超时，请核对小米实际通话状态。"
            if let voice = self.voice { await voice.stop(reason: self.notice, keepPhoneCall: true) }
            self.gatewayChanged()
        }
    }
    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) { Task { @MainActor in self.voice?.activate(audioSession) } }
    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) { Task { @MainActor in CallVoiceModel.shared.deactivate(audioSession) } }

}
struct SystemCallSettingsView: View {
    @EnvironmentObject var calls: SystemCallIntegration
    var body: some View {
        Form {
            Section("系统电话入口") {
                LabeledContent("CallKit 框架", value: "真实音频就绪后启用")
                LabeledContent("接收号码", value: "仅填入拨号页")
                Text("支持 pocketcpe://dial?number=号码。系统交回的通话意图也会先进入拨号页，不会自动拨号。").font(.footnote).foregroundStyle(.secondary)
                Text(calls.notice).font(.footnote).foregroundStyle(.secondary)
            }
            Section("尚未接通") {
                LabeledContent("锁屏新来电唤醒", value: "当前无 APNs 推送权限")
                LabeledContent("设为默认电话 App", value: "当前签名不支持")
                Text("不会用测试来电或普通录音冒充双向电话网关，也不会把短信推送包装成 VoIP 来电。紧急呼叫始终使用原厂电话。").font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("系统电话入口")
    }
}
