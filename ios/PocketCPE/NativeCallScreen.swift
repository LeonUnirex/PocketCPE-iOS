import SwiftUI

/// App call controls use real Telecom state. Native CallKit owns system UI.
struct NativeCallScreen: View {
    @EnvironmentObject var g: GatewayModel
    @EnvironmentObject var phone: CellularPhoneModel
    @EnvironmentObject var voice: CallVoiceModel
    @EnvironmentObject var contacts: ContactDirectory
    @Environment(\.dismiss) private var dismiss
    @State private var keypad = false
    @State private var tones = ""
    @State private var ending = false
    @State private var viewHeight: CGFloat = 800
    private var compact: Bool { viewHeight < 740 }
    private var call: CellularCall? { phone.calls.first(where: { $0.id == voice.callID }) ?? phone.calls.first(where: { $0.state != "disconnected" }) ?? voice.currentCall }
    private let digits = ["1","2","3","4","5","6","7","8","9","*","0","#"]
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.18, green: 0.23, blue: 0.31), Color(red: 0.04, green: 0.06, blue: 0.10)], startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
            if let call, let image = contacts.avatar(for: call.number) { Image(uiImage: image).resizable().scaledToFill().ignoresSafeArea().blur(radius: 65).opacity(0.15).allowsHitTesting(false) }
            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "chevron.down").font(.title3.weight(.semibold)).frame(width: 44, height: 44).background(.white.opacity(0.10), in: Circle()) }.accessibilityLabel("返回 PocketCPE")
                    Spacer(); Label(voice.connected ? "iPhone 通话" : "小米蜂窝电话", systemImage: voice.connected ? "waveform" : "simcard").font(.subheadline).foregroundStyle(.white.opacity(0.75)); Spacer(); Color.clear.frame(width: 44, height: 44)
                }.padding(.horizontal, 22).padding(.top, 10)
                Spacer(minLength: keypad ? 8 : 16)
                if let call {
                    if !keypad { ContactAvatar(number: call.number, name: contacts.displayName(for: call.number), size: compact ? 64 : 84).padding(.bottom, compact ? 12 : 20) }
                    Text(keypad ? (tones.isEmpty ? "拨号键盘" : tones) : (contacts.displayName(for: call.number) ?? call.number)).font(.system(size: compact ? 28 : 34, weight: .regular)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7).padding(.horizontal).privacySensitive()
                    Group { if call.state == "active", let date = call.connected { Text(date, style: .timer).monospacedDigit() } else { Text(call.label) } }.font(.title3).foregroundStyle(.white.opacity(0.72)).padding(.top, 10)
                    Spacer(minLength: keypad ? 12 : 20)
                    if keypad {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: 3), spacing: 12) {
                            ForEach(digits, id: \.self) { digit in Button { tones.append(digit); Task { await phone.perform("call.dtmf", g: g, callID: call.id, tone: digit) } } label: { Text(digit).font(.system(size: 34)).frame(width: compact ? 58 : 68, height: compact ? 58 : 68).background(.white.opacity(0.12), in: Circle()) }.disabled(!call.canDTMF || phone.submitting) }
                        }.frame(maxWidth: 310)
                    } else if call.canAnswer {
                        HStack(spacing: 85) {
                            roundControl("拒接", icon: "phone.down.fill", color: .red) { Task { await phone.perform("call.reject", g: g, callID: call.id) } }
                            roundControl("在小米接听", icon: "phone.fill", color: .green) { Task { await phone.perform("call.answer", g: g, callID: call.id) } }
                        }.disabled(phone.submitting || !phone.ready)
                    } else {
                        HStack(spacing: 30) {
                            roundControl("静音", icon: voice.muted ? "mic.slash.fill" : "mic.fill", selected: voice.muted) { Task { _ = await voice.setMuted(!voice.muted) } }.disabled(!voice.connected)
                            roundControl("拨号键盘", icon: "circle.grid.3x3.fill", selected: keypad) { keypad = true }.disabled(!call.canDTMF)
                            roundControl("音频", icon: voice.speaker ? "speaker.wave.3.fill" : "speaker.wave.2.fill", selected: voice.speaker) { voice.setSpeaker(!voice.speaker) }.disabled(!voice.connected)
                        }
                        if call.state == "active", !call.protected, !call.ownedByOther {
                            if voice.active {
                                Button { Task { await voice.stop(keepPhoneCall: true) } } label: { Label("转回小米", systemImage: "iphone.and.arrow.right.inward").font(.subheadline).padding(.vertical, 14).padding(.horizontal, 22).background(.white.opacity(0.10), in: Capsule()) }.padding(.top, 28)
                            } else {
                                Button { Task {
                                    await phone.refresh(g)
                                    guard g.permissions.contains("calls.audio") else { voice.setupNotice("请在小米为这台 iPhone 勾选实验通话音频权限。"); return }
                                    guard phone.audioAvailable else { voice.setupNotice("请在小米“蜂窝电话控制与授权”开启实验通话音频。"); return }
                                    guard let current = phone.calls.first(where: { $0.id == call.id && $0.state == "active" }) else { voice.setupNotice("通话尚未接通或状态已变化，请等待真实接通后重试。"); return }
                                    await voice.connect(current, gateway: g)
                                } } label: { Label("连接 iPhone 音频", systemImage: "waveform").font(.headline).padding(.vertical, 15).padding(.horizontal, 24).background(.white.opacity(0.18), in: Capsule()) }.disabled(phone.submitting).padding(.top, 28)
                            }
                        }
                    }
                    if !voice.notice.isEmpty && !keypad { Text(voice.notice).font(.caption).foregroundStyle(.white.opacity(0.65)).multilineTextAlignment(.center).padding(.horizontal, 30).padding(.top, 22) }
                    if !voice.active, call.state == "active" { Text("当前声音在小米").font(.caption).foregroundStyle(.white.opacity(0.7)).padding(.top, 8) }
                    Spacer(minLength: keypad ? 8 : 16)
                    if call.canHangup {
                        Button { ending = true; Task { if voice.callID == call.id { _ = await voice.hangup() } else { await phone.perform("call.hangup", g: g, callID: call.id) }; ending = false } } label: { Image(systemName: "phone.down.fill").font(.system(size: 32, weight: .medium)).frame(width: compact ? 66 : 78, height: compact ? 66 : 78).background(.red, in: Circle()) }.disabled(ending || phone.submitting).accessibilityLabel("挂断小米通话")
                    }
                    if keypad { Button("隐藏", systemImage: "chevron.down") { keypad = false }.padding(.top, 10).font(.subheadline) }
                } else {
                    ContentUnavailableView("正在核对通话状态", systemImage: "phone.connection", description: Text("结果以小米实际通话为准。"))
                }
                Spacer(minLength: keypad ? 8 : 16)
            }.padding(.bottom, 16)
        }.foregroundStyle(.white).preferredColorScheme(.dark)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewHeight = $0 }
            .onChange(of: phone.calls.map { $0.id + $0.state }) { _, _ in if phone.callsObserved && phone.calls.isEmpty && !voice.active { dismiss() } }
    }
    private func roundControl(_ title: String, icon: String, color: Color = .white.opacity(0.15), selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { VStack(spacing: 10) { Image(systemName: icon).font(.system(size: 28, weight: .medium)).foregroundStyle(selected ? Color.black : .white).frame(width: compact ? 64 : 76, height: compact ? 64 : 76).background(selected ? Color.white : color, in: Circle()); Text(title).font(.subheadline).foregroundStyle(.white) } }.buttonStyle(.plain)
    }
}
