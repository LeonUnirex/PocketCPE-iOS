import SwiftUI
import AVFoundation
struct VoiceSettingsView: View {
    private var licenseText: String { guard let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt") else { return "许可说明暂不可用" }; return (try? String(contentsOf: url, encoding: .utf8)) ?? "许可说明暂不可用" }
    @EnvironmentObject var g: GatewayModel
    @EnvironmentObject var phone: CellularPhoneModel
    @EnvironmentObject var voice: CallVoiceModel
    @EnvironmentObject var systemCalls: SystemCallIntegration
    @State private var microphoneNotice = ""
    var body: some View {
        Form {
            Section("iPhone 通话") {
                Toggle("接通后自动连接 iPhone 音频", isOn: $voice.useIPhoneForNextCall).disabled(!g.permissions.contains("calls.audio") || !phone.audioAvailable)
                Text("需先在小米启用实验音频并为此 iPhone 授予通话音频权限。拨号后请保持 App 前台，音频接通后可使用系统通话界面。").font(.footnote).foregroundStyle(.secondary)
                Toggle("音频连接丢失时挂断小米通话", isOn: $voice.endOnDisconnect)
                Text("默认关闭：音频故障时保留小米电话。只有开启此选项，才会在已接管的本通音频断线时尝试挂断，结果以小米实际状态为准；不用时请主动挂断，避免持续计费。").font(.footnote).foregroundStyle(.secondary)
            }
            Section("当前状态") {
                LabeledContent("音频", value: voice.connected ? "通道已连接" : voice.active ? "连接中" : "未连接")
                if voice.active { LabeledContent("接收音频包", value: String(voice.downPackets)); LabeledContent("发送音频包", value: String(voice.upPackets)) }
                if !voice.nativePhase.isEmpty { LabeledContent("原厂通道阶段", value: voice.nativePhase) }
                if !voice.nativeRoute.isEmpty { LabeledContent("原厂音频路径", value: voice.nativeRoute) }
                Text("音频通道、双方实际听音、物理麦克风隔离是不同验收项。本版不会录音保存，真实声音仍需在自己的测试电话中验证。").font(.footnote).foregroundStyle(.secondary)
            }
            Section("系统体验") {
                Toggle("App 运行时使用系统来电界面", isOn: $systemCalls.systemIncomingEnabled).disabled(!g.permissions.contains("calls.audio") || !phone.audioAvailable)
                Button("准备 iPhone 麦克风权限") { Task { microphoneNotice = await AVAudioApplication.requestRecordPermission() ? "麦克风权限已就绪" : "请在系统设置中允许麦克风权限" } }
                if !microphoneNotice.isEmpty { Text(microphoneNotice).font(.footnote).foregroundStyle(.secondary) }
                Text("仅显示小米实际来电。系统接听后会尝试连接音频；失败时电话可能仍在小米接通，须检查并处理。首次使用先准备麦克风权限。").font(.footnote).foregroundStyle(.secondary)
                Text("音频通道和真实通话就绪后才交给 CallKit。进行中的系统通话与灵动岛由 iOS 显示；当前没有锁屏新来电的 APNs 唤醒能力。").font(.footnote).foregroundStyle(.secondary)
                NavigationLink("系统电话入口") { SystemCallSettingsView() }
            }
            Section("开源许可") { NavigationLink("第三方组件") { ScrollView { Text(licenseText).font(.caption).textSelection(.enabled).padding() }.navigationTitle("第三方组件") } }
        }.navigationTitle("通话与音频").navigationBarTitleDisplayMode(.inline)
    }
}
