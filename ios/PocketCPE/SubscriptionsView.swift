import SwiftUI

struct SubscriptionSummary: Decodable, Identifiable {
    let id: String
    let name: String
    let url: String
    let nodeCount: Int
    let selected: Bool
    let updated: String
    let canRollback: Bool
    let origin: String?
    let nodeDNSConfigured: Bool?
    enum CodingKeys: String, CodingKey { case id, name, url, selected, updated, origin; case nodeDNSConfigured = "node_dns_configured", nodeCount = "node_count", canRollback = "can_rollback" }
}
struct SubscriptionJob: Decodable {
    let state: String
    let error: String?
    let subscriptionID: String?
    enum CodingKeys: String, CodingKey { case state, error; case subscriptionID = "subscription_id" }
    var label: String { state == "running" ? "正在下载并校验…" : state == "completed" ? "订阅更新完成" : GatewayError.explain(error ?? "request_failed") }
}
struct SubscriptionResponse: Decodable { let items: [SubscriptionSummary]; let job: SubscriptionJob? }
struct ManagedNode: Decodable, Identifiable {
    let name: String
    let displayName: String?
    let transport: String?
    let selected: Bool
    let subscriptionName: String?
    var id: String { name }
    var label: String { displayName ?? name }
    enum CodingKeys: String, CodingKey { case name, transport, selected; case displayName = "display_name", subscriptionName = "subscription_name" }
}
struct SubscriptionNodes: Decodable { let items: [ManagedNode]; let active: Bool }
func decoded<T: Decodable>(_ type: T.Type, from value: Any) throws -> T { try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value)) }

struct SubscriptionsView: View {
    @EnvironmentObject var g: GatewayModel
    @Environment(\.scenePhase) private var phase
    @State private var response: SubscriptionResponse?
    @State private var error = ""
    @State private var adding = false
    @State private var loading = false
    var body: some View {
        List {
            Section {
                Label("由 PocketCPE 独立管理 Mihomo 订阅，开启 CPE 后为热点客户端提供统一分流。", systemImage: "network").font(.footnote).foregroundStyle(.secondary)
                if let job = response?.job { HStack { if job.state == "running" { ProgressView() }; Text(job.label).font(.footnote).foregroundStyle(job.state == "failed" ? Color.orange : Color.secondary) } }
            }
            if let response {
                if response.items.isEmpty { ContentUnavailableView("尚无订阅", systemImage: "link", description: Text("添加你的 HTTPS 订阅链接，校验成功后选择使用。")) }
                ForEach(response.items) { sub in
                    NavigationLink { SubscriptionDetailView(initial: sub) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack { Text(sub.name).font(.headline); Spacer(); if sub.selected { Label("使用中", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.teal) } }
                            Text(sub.url).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).privacySensitive()
                            Text("\(sub.nodeCount) 个节点").font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }
                }
            } else if loading { ProgressView("读取订阅…") }
            if !error.isEmpty { Section { Text(error).font(.footnote).foregroundStyle(.orange); Button("重新读取") { Task { await load() } } } }
            Section("兼容范围") {
                Text("支持 Mihomo YAML/JSON、sing-box JSON 和 VMess 链接/Base64；目前支持 VMess TCP / WebSocket。只导入节点，不采用订阅中的系统路由或管理端口。更新失败保留旧版本。").font(.footnote).foregroundStyle(.secondary)
                Text("完整地址可能包含订阅密钥，请勿公开分享本页。").font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("订阅管理")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("添加订阅", systemImage: "plus") { adding = true }.disabled(!g.online || !g.canManageNetwork).accessibilityIdentifier("addSubscription") } }
            .sheet(isPresented: $adding, onDismiss: { Task { await load() } }) { AddSubscriptionView() }
            .refreshable { await load() }
            .task(id: phase) {
                guard phase == .active else { return }; await load()
                while !Task.isCancelled { try? await Task.sleep(for: .seconds(2)); if response?.job?.state == "running" { await load() } }
            }
            .onChange(of: g.canManageNetwork) { _, allowed in if allowed { Task { await load() } } }
    }
    private func load() async {
        guard !loading, g.online else { return }; loading = true; defer { loading = false }
        do { response = try decoded(SubscriptionResponse.self, from: await g.request("network/subscriptions")); error = "" }
        catch { self.error = error.localizedDescription }
    }
}

struct AddSubscriptionView: View {
    @EnvironmentObject var g: GatewayModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var busy = false
    @State private var error = ""
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            Form {
                Section("订阅") {
                    TextField("名称，例如我的订阅", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("subscriptionName")
                    TextField("https://… 完整地址", text: $url, axis: .vertical).lineLimit(2...5).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().focused($focused).privacySensitive().accessibilityIdentifier("subscriptionURL")
                    PasteButton(payloadType: String.self) { values in if let value = values.first { url = value.trimmingCharacters(in: .whitespacesAndNewlines) } }
                }
                Section { Text("链接将通过已配对的加密管理连接交给小米下载和校验；不会上传到第三方转换网站。完整地址仅对获准的网络管理员显示。").font(.footnote).foregroundStyle(.secondary) }
                if !error.isEmpty { Section { Text(error).foregroundStyle(.orange).font(.footnote) } }
                Section { Button { Task { await add() } } label: { HStack { Text("下载并校验"); Spacer(); if busy { ProgressView() } } }.disabled(busy || !g.online).accessibilityIdentifier("submitSubscription") }
            }.navigationTitle("添加订阅").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                    ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("完成") { focused = false } }
                }
        }
    }
    private func add() async {
        let link = url.trimmingCharacters(in: .whitespacesAndNewlines), title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { error = "请输入订阅名称。"; return }
        guard let c = URLComponents(string: link), c.scheme == "https", c.host != nil, c.user == nil, c.password == nil else { error = "请输入完整的 HTTPS 订阅地址。"; return }
        busy = true; defer { busy = false }; focused = false
        do { let _ = try await g.request("network/subscriptions/import", body: ["name": title, "url": link]); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

struct SubscriptionDetailView: View {
    @EnvironmentObject var g: GatewayModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var sub: SubscriptionSummary
    @State private var nodes: [ManagedNode] = []
    @State private var job: SubscriptionJob?
    @State private var busy = false
    @State private var error = ""
    @State private var confirmRemove = false
    @State private var confirmRollback = false
    init(initial: SubscriptionSummary) { _sub = State(initialValue: initial) }
    var body: some View {
        List {
            Section("订阅来源") {
                Text(sub.name).font(.headline)
                Text(sub.url).font(.footnote.monospaced()).textSelection(.enabled).privacySensitive().accessibilityIdentifier("realSubscriptionURL")
                LabeledContent("节点数", value: String(sub.nodeCount))
                LabeledContent("节点专用 DNS", value: sub.nodeDNSConfigured == true ? "已配置 · HTTPS 证书校验" : "默认解析")
                if let date = gatewayDate(sub.updated) { LabeledContent("更新时间") { Text(date, style: .relative) } }
                if sub.origin == "local_snapshot" { Text("当前版本由先前授权的本地配置导入，尚未通过链接更新。").font(.caption).foregroundStyle(.secondary) }
                if !sub.selected { Button("使用这份订阅") { Task { await operate("select") } }.disabled(busy || !g.online) }
                else { Label("当前使用的订阅", systemImage: "checkmark.circle.fill").foregroundStyle(.teal) }
                Button("更新订阅", systemImage: "arrow.clockwise") { Task { await operate("refresh") } }.disabled(busy || job?.state == "running" || !g.online)
                if sub.canRollback { Button("恢复上一版本", systemImage: "clock.arrow.circlepath") { confirmRollback = true }.disabled(busy || !g.online) }
            }
            if let job, job.subscriptionID == sub.id { Section { HStack { if job.state == "running" { ProgressView() }; Text(job.label).font(.footnote) } } }
            Section("节点") {
                if sub.selected { NavigationLink { NodeListView() } label: { Label("节点选择与延迟检测", systemImage: "speedometer") } }
                else { Text("先使用这份订阅，再到“节点与测速”选择或检测节点。").font(.footnote).foregroundStyle(.secondary) }
            }
            if !error.isEmpty { Section { Text(error).foregroundStyle(.orange).font(.footnote) } }
            Section { Button("删除这份订阅", role: .destructive) { confirmRemove = true }.disabled(sub.selected || busy || !g.online); if sub.selected { Text("当前订阅需先切换后才能删除。").font(.caption).foregroundStyle(.secondary) } }
        }.navigationTitle(sub.name).navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("删除这份订阅？", isPresented: $confirmRemove, titleVisibility: .visible) { Button("删除", role: .destructive) { Task { await operate("remove") } } } message: { Text("只删除 PocketCPE 中保存的这份订阅。") }
            .confirmationDialog("恢复上一份节点版本？", isPresented: $confirmRollback, titleVisibility: .visible) { Button("恢复上一版本") { Task { await operate("rollback") } } } message: { Text("需先停止 CPE 与共享，当前版本仍会保留供再次恢复。") }
            .refreshable { await load() }
            .task(id: phase) { guard phase == .active else { return }; await load(); while !Task.isCancelled { try? await Task.sleep(for: .seconds(2)); if job?.state == "running" { await load() } } }
    }
    private func load() async {
        do {
            let response = try decoded(SubscriptionResponse.self, from: await g.request("network/subscriptions"))
            if let value = response.items.first(where: { $0.id == sub.id }) { sub = value }
            job = response.job
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    private func operate(_ action: String) async {
        guard !busy else { return }; busy = true; defer { busy = false }
        do { let _ = try await g.request("network/subscriptions/" + action, body: ["id": sub.id]); if action == "remove" { dismiss() } else { await load() } }
        catch { self.error = error.localizedDescription }
    }
    private func choose(_ node: ManagedNode) async {
        guard !busy else { return }; busy = true; defer { busy = false }
        do { let _ = try await g.request("network/select", body: ["name": node.name]); await load(); await g.refresh(force: true) }
        catch { self.error = error.localizedDescription }
    }
}
