import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var g: GatewayModel
    @EnvironmentObject var contacts: ContactDirectory
    @State private var forget = false
    @State private var editAddress = false
    @State private var clearContacts = false
    var body: some View {
        List {
            Section("网关管理") {
                NavigationLink("设备授权") { DeviceListView() }
            }
            Section("通知与系统电话") {
                NavigationLink("短信通知") { SMSNotificationSettingsView() }
                NavigationLink("系统电话入口") { SystemCallSettingsView() }
            }
            Section("开发中") {
                NavigationLink("已连接设备") { UnavailableView(title: "已连接设备", reason: "热点客户端事件接口尚未接入；不把 ARP 缓存伪装成在线列表。") }
                NavigationLink("双卡管理") { UnavailableView(title: "双卡管理", reason: "活动卡详情与安全切卡接口正在开发。") }
                NavigationLink("通话记录") { UnavailableView(title: "通话记录", reason: "真实通信权限及原厂通话记录尚未接入。") }
            }
            Section("本机通讯录") {
                LabeledContent("已载入电话号码", value: String(contacts.entries.count))
                Button(contacts.loading ? "正在导入…" : "导入获准访问的通讯录", systemImage: "person.crop.circle.badge.plus") { Task { await contacts.importAuthorized() } }.disabled(contacts.loading)
                Text(contacts.notice).font(.footnote).foregroundStyle(.secondary)
                if !contacts.entries.isEmpty { Button("清除本 App 的联系人缓存", role: .destructive) { clearContacts = true } }
            }
            Section("网关状态") {
                LabeledContent("连接", value: g.connection.title)
                LabeledContent("运行模式", value: g.modeLabel)
                LabeledContent("温度", value: g.number("battery_temperature_c").map { String(format: "%.1f °C", $0) } ?? "不可用")
                LabeledContent("电池端放电功率", value: g.number("power_w").map { String(format: "%.2f W", $0) } ?? "不可用")
                LabeledContent("信号 / 频段", value: "接口未接入")
                LabeledContent("通话音频", value: "尚未接入")
                Text("充电电流不作为整机功耗；续航尚未校准。").font(.footnote).foregroundStyle(.secondary)
            }
            Section("连接与配对") {
                Text(g.address).font(.footnote).textSelection(.enabled)
                Text(g.fingerprint).font(.caption2.monospaced()).textSelection(.enabled)
                if !g.deviceID.isEmpty { LabeledContent("本机授权 ID", value: String(g.deviceID.suffix(8))).font(.caption) }
                Button(g.paused ? "恢复连接" : "暂停连接", systemImage: g.paused ? "play.circle" : "pause.circle") {
                    if g.paused { Task { await g.resumeConnection() } } else { g.pauseConnection() }
                }.accessibilityIdentifier("pauseConnection")
                Text("暂停或网络中断都保留配对，不需要重新扫码。").font(.footnote).foregroundStyle(.secondary)
                Button("更新管理地址（保留授权）") { editAddress = true }
                Button("重新扫码核对配对") { g.pairAddress = g.address; g.pairFingerprint = g.fingerprint; g.code = ""; g.showPairing = true }.disabled(g.busy)
                if !g.migrationNotice.isEmpty { Text(g.migrationNotice).font(.footnote).foregroundStyle(.orange) }
                Button("解除此 iPhone 的本机配对", role: .destructive) { forget = true }.disabled(g.busy).accessibilityIdentifier("forgetPairing")
            }
            if !g.message.isEmpty { Section { Text(g.message).font(.footnote).foregroundStyle(.secondary) } }
        }.navigationTitle("设置")
            .sheet(isPresented: $editAddress) { GatewayAddressView() }
            .confirmationDialog("解除本机配对？", isPresented: $forget, titleVisibility: .visible) {
                Button("解除本机配对", role: .destructive) { g.forgetGateway() }
            } message: { Text("这会清除本 iPhone 保存的网关凭据。仅想暂时断开，请使用“暂停连接”。小米和其他设备的数据不会删除。") }
            .confirmationDialog("清除本 App 缓存的联系人？", isPresented: $clearContacts, titleVisibility: .visible) {
                Button("清除缓存", role: .destructive) { contacts.clear() }
            } message: { Text("只清除内存中的本地副本，不会修改 iPhone 系统通讯录。") }
    }
}
struct GatewayAddressView: View {
    @EnvironmentObject var g: GatewayModel
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var error = ""
    @State private var busy = false
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            Form {
                Section("小米当前管理地址") { TextField("https://192.168.…:18443", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().focused($focused) }
                Section { Text("只更新地址，继续使用已保存的证书指纹和授权。证书不匹配时不会发送管理凭据，也不会覆盖原地址。").font(.footnote).foregroundStyle(.secondary) }
                if !error.isEmpty { Text(error).foregroundStyle(.orange).font(.footnote) }
                Button(busy ? "正在验证…" : "验证并恢复连接") { Task { busy = true; defer { busy = false }; do { try await g.updateAddress(address.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() } catch { self.error = error.localizedDescription } } }.disabled(busy)
            }.navigationTitle("更新管理地址").navigationBarTitleDisplayMode(.inline)
                .onAppear { address = g.address }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }; ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { focused = false } } }
        }
    }
}
struct DeviceListView: View {
    @EnvironmentObject var g: GatewayModel
    @State private var showRevoked = false
    @State private var revokeID: String?
    private var visible: [[String: Any]] { g.devices.filter { showRevoked || $0["revoked"] as? Bool != true } }
    var body: some View {
        List {
            Section { Toggle("显示已撤销的历史记录", isOn: $showRevoked); Text("同名设备不一定是同一台。请核对 ID、最近连接时间和“本机”标记，再撤销旧授权。").font(.footnote).foregroundStyle(.secondary) }
            ForEach(Array(visible.enumerated()), id: \.offset) { _, d in
                let id = d["id"] as? String ?? ""
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text(d["name"] as? String ?? "设备").font(.headline); if id == g.deviceID { Text("本机").font(.caption).foregroundStyle(.teal) } }
                    Text("ID：" + String(id.suffix(8))).font(.caption.monospaced()).foregroundStyle(.secondary)
                    if let date = gatewayDate(d["last_seen"]), date.timeIntervalSince1970 > 0 { Text("最近连接：" + date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary) }
                    else { Text("尚无最近连接记录").font(.caption).foregroundStyle(.secondary) }
                    Text((d["permissions"] as? [String] ?? []).joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                    if d["revoked"] as? Bool == true { Text("已撤销").font(.caption) }
                    else { Button("撤销授权", role: .destructive) { revokeID = id } }
                }.padding(.vertical, 3)
            }
            if !g.sectionNotice.isEmpty { Text(g.sectionNotice).font(.footnote).foregroundStyle(.orange) }
        }.navigationTitle("设备授权").task { await g.loadDevices() }.refreshable { await g.loadDevices() }
            .confirmationDialog("撤销这条设备授权？", isPresented: Binding(get: { revokeID != nil }, set: { if !$0 { revokeID = nil } }), titleVisibility: .visible) {
                Button("撤销", role: .destructive) { let id = revokeID ?? ""; revokeID = nil; Task { await g.revoke(id) } }
            } message: { Text(revokeID == g.deviceID ? "这是当前 iPhone 的授权，撤销后将无法管理网关。" : "仅撤销选中的记录，不会合并或删除其他同名设备。") }
    }
}
struct UnavailableView: View {
    let title: String
    let reason: String
    var body: some View { ContentUnavailableView(title, systemImage: "wrench.and.screwdriver", description: Text(reason)).navigationTitle(title) }
}
