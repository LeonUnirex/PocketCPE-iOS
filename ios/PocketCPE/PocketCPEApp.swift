import SwiftUI
import Charts

@main struct PocketCPEApp: App {
 @StateObject private var gateway = GatewayModel()
 @StateObject private var contacts = ContactDirectory()
 @StateObject private var conversationPreferences = ConversationPreferences()
 @StateObject private var reminders = SMSNotifications.shared
 @StateObject private var systemCalls = SystemCallIntegration.shared
 @StateObject private var voice = CallVoiceModel.shared
 @StateObject private var phone = CellularPhoneModel()
 @StateObject private var checks = NetworkDiagnostics()
 @Environment(\.scenePhase) private var scene
 var body: some Scene {
  WindowGroup {
   RootView().environmentObject(gateway).environmentObject(contacts).environmentObject(conversationPreferences).environmentObject(reminders).environmentObject(systemCalls).environmentObject(phone).environmentObject(voice)
    .onOpenURL { if !systemCalls.handle($0, gateway: gateway) { gateway.importPair($0) } }
    .onContinueUserActivity("INStartCallIntent") { systemCalls.handle($0, gateway: gateway) }
    .onChange(of: gateway.fingerprint) { _, _ in phone.clear(); systemCalls.gatewayChanged(); if voice.active { Task { await voice.stop(reason: "网关身份已改变，音频已断开。") } } }
    .onChange(of: reminders.openMessages) { _, value in if value { gateway.selectedTab = 2; reminders.openMessages = false } }
    .task(id: scene) { guard scene == .active else { return }; await reminders.refreshAuthorization(); while !Task.isCancelled { await reminders.poll(gateway: gateway); do { try await Task.sleep(for: .seconds(6)) } catch { return } } }
    .onChange(of: scene) { _, value in gateway.foreground = value == .active; if value == .active { gateway.restoreCredentials(); Task { await gateway.refresh(force: true) } } }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in gateway.restoreCredentials() }
    .task {
     if ProcessInfo.processInfo.arguments.contains("--pocketcpe-network-check") { await checks.run(gateway: gateway, verifyNodeControl: ProcessInfo.processInfo.arguments.contains("--pocketcpe-verify-node-control")) }
     while !Task.isCancelled { await gateway.refresh(); if gateway.online && gateway.foreground { await phone.refresh(gateway); if phone.callsObserved { voice.observe(phone.calls, gateway: gateway); systemCalls.observe(phone.calls, gateway: gateway, phone: phone) } } else { phone.clear() }; try? await Task.sleep(for: .seconds(2)) }
    }
    .overlay { if scene == .background { ZStack { Color(.systemBackground).ignoresSafeArea(); Label("PocketCPE", systemImage: "lock.shield").font(.title2).foregroundStyle(.secondary) } } }
  }
 }
}
struct ConnectionBanner: View {
 @EnvironmentObject var g: GatewayModel
 var body: some View {
  if !g.online {
   HStack(spacing: 10) {
    Image(systemName: g.paused ? "pause.circle" : "wifi.exclamationmark")
    VStack(alignment: .leading, spacing: 3) { Text(g.connection.title).font(.caption.weight(.medium)); if let date = g.lastUpdated { Text("上次更新：" + date.formatted(date: .omitted, time: .shortened)).font(.caption2) } }
    Spacer()
    Button(g.paused ? "恢复" : "重连") { Task { if g.paused { await g.resumeConnection() } else { await g.refresh(force: true) } } }.font(.caption.weight(.semibold)).accessibilityIdentifier("reconnectGateway")
   }.padding(.horizontal).padding(.vertical, 10).background(Color.orange.opacity(0.12))
  }
 }
}
struct RootView: View {
 @EnvironmentObject var g: GatewayModel
 @EnvironmentObject var phone: CellularPhoneModel
 var body: some View {
  Group {
   if g.connected {
    TabView(selection: $g.selectedTab) {
     NavigationStack { OverviewView() }.tabItem { Label("总览", systemImage: "antenna.radiowaves.left.and.right") }.tag(0)
     NavigationStack { NetworkView() }.tabItem { Label("网络", systemImage: "network") }.tag(1)
     NavigationStack { SMSView() }.tabItem { Label("信息", systemImage: "message") }.tag(2)
     NavigationStack { CallsView() }.tabItem { Label("电话", systemImage: "phone") }.tag(3)
     NavigationStack { SettingsView() }.tabItem { Label("设置", systemImage: "gearshape") }.tag(4)
    }.safeAreaInset(edge: .top, spacing: 0) {
        VStack(spacing: 0) { ConnectionBanner(); if phone.calls.contains(where: { $0.state == "ringing" && !$0.ownedByOther }) {
            HStack { Label("小米有来电 · 声音在小米", systemImage: "phone.arrow.down.left.fill"); Spacer(); Button("查看") { g.selectedTab = 3 } }.font(.subheadline).padding(12).background(.green.opacity(0.12))
        } }
    }
   } else if g.credentialIssue {
    ContentUnavailableView { Label("配对凭据暂不可用", systemImage: "lock.shield") } description: { Text(g.message) } actions: { Button("解锁后重试") { g.restoreCredentials() } }
   } else { PairView() }
  }.tint(.teal).sheet(isPresented: $g.showPairing, onDismiss: { g.cancelPairing() }) { PairView() }
 }
}
struct PairView:View{
 @EnvironmentObject var g:GatewayModel;@State var scan=false
 var body:some View{NavigationStack{Form{Section{VStack(alignment:.leading,spacing:10){Image(systemName:"antenna.radiowaves.left.and.right").font(.system(size:42)).foregroundStyle(.teal);Text("PocketCPE").font(.largeTitle.bold());Text("Personal Cellular Gateway").foregroundStyle(.secondary);Text("在小米控制器生成二维码。连接热点后仍需小米本地批准设备权限。").font(.footnote)}}
 Section("安全配对"){
 if g.connected && g.pairFingerprint.lowercased() == g.fingerprint.lowercased() {
  Button("使用已有授权恢复连接", systemImage:"arrow.triangle.2.circlepath") { Task { do { try await g.updateAddress(g.pairAddress); g.showPairing=false } catch { g.message=error.localizedDescription } } }.accessibilityIdentifier("resumeExistingPairing")
  Text("识别到已配对的网关。优先恢复原连接，不会新增设备授权。").font(.footnote).foregroundStyle(.secondary)
 }
 Button("扫描小米配对二维码",systemImage:"qrcode.viewfinder"){scan=true};TextField("HTTPS 管理地址",text:$g.pairAddress).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled();TextField("证书 SHA-256 指纹",text:$g.pairFingerprint).textInputAutocapitalization(.never).autocorrectionDisabled();TextField("配对码",text:$g.code).textInputAutocapitalization(.never).autocorrectionDisabled();TextField("此设备名称",text:$g.name);Button{Task{await g.pair()}}label:{HStack{Text(g.busy ? "等待本机批准…":"申请配对");Spacer();if g.busy{ProgressView()}}}.disabled(g.busy).accessibilityIdentifier("requestPairing")}
 if !g.message.isEmpty{Section{Text(g.message).font(.footnote)}};Section{Text("凭据保存在本机 Keychain。证书指纹必须与小米显示的一致，客户端不会信任其他自签名证书。").font(.footnote).foregroundStyle(.secondary)}
 }.navigationTitle("你的蜂窝网关").sheet(isPresented:$scan){QRScanner{value in if let uri=URL(string:value){g.importPair(uri)};scan=false}}}}
}
struct MetricCard:View{let title:String;let value:String;let symbol:String
 var body:some View{VStack(alignment:.leading,spacing:15){Label(title,systemImage:symbol).font(.caption).foregroundStyle(.secondary);Text(value).font(.title2.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)}.frame(maxWidth:.infinity,alignment:.leading).padding(20).background(.background,in:RoundedRectangle(cornerRadius:20))}}
func bytes(_ n:Double?)->String{guard let n else{return "不可用"};return ByteCountFormatter.string(fromByteCount:Int64(max(0,n)),countStyle:.binary)}
struct OverviewView:View{
 @EnvironmentObject var g:GatewayModel
 var body:some View{ScrollView{VStack(alignment:.leading,spacing:18){HStack{Text(g.simulation ? "模拟环境":"小米 15").font(.caption.bold()).foregroundStyle(.teal);Spacer();Text(g.modeLabel).font(.caption)}
 if g.simulation{Text("演示数据；不会拨打电话或发送短信").font(.footnote).foregroundStyle(.orange)}
 LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:14){MetricCard(title:"下载",value:bytes(g.number("download_bps"))+"/s",symbol:"arrow.down");MetricCard(title:"上传",value:bytes(g.number("upload_bps"))+"/s",symbol:"arrow.up");MetricCard(title:"电量",value:g.number("battery_percent").map{String(format:"%.0f%%",$0)} ?? "不可用",symbol:"battery.75percent");MetricCard(title:"今日流量",value:bytes(g.number("day_bytes")),symbol:"chart.bar")}
 VStack(alignment:.leading){Text("连接的每一刻").font(.headline);Chart(g.history){p in LineMark(x:.value("时间",p.time),y:.value("下载",p.down)).foregroundStyle(.teal).interpolationMethod(.catmullRom)}.frame(height:170).chartXAxis(.hidden);Text("蜂窝接口总流量，包含手机自身流量").font(.caption).foregroundStyle(.secondary)}.padding().background(.background,in:RoundedRectangle(cornerRadius:20))
 Button{Task{await g.toggleMode()}}label:{HStack{Label(g.mode == "cpe" ? "退出 CPE 模式":"开启 CPE 模式",systemImage:"power");Spacer();if g.busy{ProgressView()}}.padding()}.buttonStyle(.borderedProminent).disabled(g.busy || !g.online || !g.permissions.contains("mode.write"))
 Text("开启 CPE 后由小米统一处理热点分流。具体可用协议以网络页的实际状态为准。").font(.footnote).foregroundStyle(.secondary)
 if !g.message.isEmpty{Text(g.message).font(.footnote).foregroundStyle(.orange)}
 }.padding()}.background(Color(.systemGroupedBackground)).navigationTitle("PocketCPE")}
}
