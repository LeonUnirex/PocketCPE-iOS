import SwiftUI

struct NetworkView: View {
    @EnvironmentObject var g: GatewayModel
    private var network: [String: Any] { g.status["network"] as? [String: Any] ?? [:] }
    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "antenna.radiowaves.left.and.right").font(.title).foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 4) { Text(g.mode == "cpe" ? "CPE 已开启" : "手机模式").font(.headline); Text(g.mode == "cpe" ? "热点 IPv4 自动分流" : "开启后连接热点即可使用").font(.subheadline).foregroundStyle(.secondary) }
                    Spacer()
                    if g.busy { ProgressView() }
                }.padding(.vertical, 6)
                Button(g.mode == "cpe" ? "退出 CPE 模式" : "开启 CPE 模式", systemImage: "power") { Task { await g.toggleMode() } }
                    .disabled(g.busy || !g.online || !g.permissions.contains("mode.write"))
            }
            Section("网络管理") {
                NavigationLink { NodeListView() } label: { Label { VStack(alignment: .leading, spacing: 4) { Text("节点与测速"); Text(network["node"] as? String ?? "选择节点、检测延迟").font(.caption).foregroundStyle(.secondary).lineLimit(1) } } icon: { Image(systemName: "speedometer") } }
                NavigationLink { SubscriptionsView() } label: { Label { VStack(alignment: .leading, spacing: 4) { Text("订阅管理"); Text(network["subscription_name"] as? String ?? "导入与更新订阅").font(.caption).foregroundStyle(.secondary) } } icon: { Image(systemName: "link") } }
            }
            Section("诊断") {
                NavigationLink { NetworkDiagnosticsView() } label: { Label("检查 iPhone 连接", systemImage: "wifi") }
                NavigationLink { NetworkServiceDetailsView() } label: { Label("服务详情", systemImage: "info.circle") }
            }
            if !g.message.isEmpty { Section { Text(g.message).font(.footnote).foregroundStyle(.orange) } }
        }.navigationTitle("网络").refreshable { await g.refresh(force: true) }
    }
}

struct NodeDelay: Decodable, Identifiable {
    let name: String
    let state: String
    let latencyMS: Int?
    let checkedAt: String?
    let stale: Bool?
    var id: String { name }
    enum CodingKeys: String, CodingKey { case name, state, stale; case latencyMS = "latency_ms", checkedAt = "checked_at" }
    var label: String {
        switch state { case "ok": return latencyMS.map { "\($0) ms" } ?? "未检测"
        case "queued": return "等待中"; case "testing": return "检测中"; case "failed": return "超时/失败"; case "cancelled": return "已取消"; default: return "未检测" }
    }
    var color: Color { if stale == true { return .secondary }; if state == "failed" { return .red }; if let ms = latencyMS { return ms < 250 ? .green : .orange }; return .secondary }
}
struct NodeDelayProgress: Decodable { let state: String; let total: Int; let completed: Int }
struct NodeDelayResponse: Decodable { let items: [NodeDelay]; let job: NodeDelayProgress? }

struct NodeListView: View {
    @EnvironmentObject var g: GatewayModel
    @Environment(\.scenePhase) private var phase
    @State private var nodes: [ManagedNode] = []
    @State private var delays = NodeDelayResponse(items: [], job: nil)
    @State private var search = ""
    @State private var sortByDelay = false
    @State private var busy = false
    @State private var notice = ""
    private var testing: Bool { delays.job?.state == "running" }
    private var canTest: Bool { g.online && g.canManageNetwork && g.mode == "cpe" && !testing && !busy }
    private var results: [String: NodeDelay] { Dictionary(delays.items.map { ($0.name, $0) }, uniquingKeysWith: { _, b in b }) }
    private var visible: [ManagedNode] {
        let filtered = nodes.filter { search.isEmpty || $0.label.localizedCaseInsensitiveContains(search) }
        guard sortByDelay else { return filtered }
        return filtered.sorted { a, b in
            let x = results[a.name], y = results[b.name]
            let ax = x?.state == "ok" && x?.stale != true ? x?.latencyMS ?? Int.max : Int.max
            let by = y?.state == "ok" && y?.stale != true ? y?.latencyMS ?? Int.max : Int.max
            return ax == by ? a.label.localizedStandardCompare(b.label) == .orderedAscending : ax < by
        }
    }
    var body: some View {
        List {
            Section {
                Button { Task { await test(nil) } } label: { Label(testing ? "正在检测 \(delays.job?.completed ?? 0)/\(delays.job?.total ?? 0)" : "检测全部节点", systemImage: "speedometer") }.disabled(!canTest)
                    .accessibilityIdentifier("testAllNodes")
                if testing, let job = delays.job { ProgressView(value: Double(job.completed), total: Double(max(1, job.total))) }
                if g.mode != "cpe" { Text("先开启 CPE 模式，再检测节点。已有结果仍可查看。").font(.footnote).foregroundStyle(.secondary) }
            } footer: { Text("从小米发起 HTTPS 延迟检测，不自动切换节点。点右侧可单独检测；10 分钟前的结果标记为过期。") }
            Section("\(nodes.count) 个节点") {
                ForEach(visible) { node in
                    HStack(spacing: 12) {
                        Button { Task { await select(node) } } label: {
                            HStack { Image(systemName: node.selected ? "checkmark.circle.fill" : "circle").foregroundStyle(node.selected ? .teal : .secondary)
                                VStack(alignment: .leading, spacing: 5) { Text(node.label).foregroundStyle(.primary); Text(node.transport ?? "未知传输").font(.caption).foregroundStyle(.secondary) }; Spacer(minLength: 0) }
                        }.buttonStyle(.borderless).disabled(!g.online || !g.canManageNetwork || busy)
                        Button { Task { await test(node.name) } } label: {
                            VStack(spacing: 3) { Text(results[node.name]?.label ?? "检测").font(.caption.monospacedDigit()).foregroundStyle(results[node.name]?.color ?? .teal)
                                if results[node.name]?.stale == true { Text("已过期").font(.caption2).foregroundStyle(.secondary) } }
                                .frame(minWidth: 64, minHeight: 40)
                        }.buttonStyle(.borderless).disabled(!canTest).accessibilityLabel("检测 \(node.label) 延迟")
                    }.padding(.vertical, 4)
                }
                if nodes.isEmpty { Text("请先导入并选择订阅。").foregroundStyle(.secondary) }
                else if visible.isEmpty { Text("没有匹配的节点").foregroundStyle(.secondary) }
            }
            if !notice.isEmpty { Section { Text(notice).font(.footnote).foregroundStyle(.orange) } }
        }.navigationTitle("节点与测速").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "搜索节点")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Menu { Picker("排序", selection: $sortByDelay) { Text("订阅原顺序").tag(false); Text("延迟从低到高").tag(true) } } label: { Image(systemName: "arrow.up.arrow.down") }.accessibilityLabel("节点排序") } }
            .refreshable { await load() }
            .task(id: phase) { guard phase == .active else { return }; await load(); while !Task.isCancelled { do { try await Task.sleep(for: .seconds(1)) } catch { return }; if testing && g.online { await loadDelays() } } }
    }
    private func load() async {
        do { nodes = try decoded([ManagedNode].self, from: await g.request("network/nodes")); await loadDelays() } catch { notice = error.localizedDescription }
    }
    private func loadDelays() async { do { delays = try decoded(NodeDelayResponse.self, from: await g.request("network/delays")); notice = "" } catch { notice = error.localizedDescription } }
    private func test(_ name: String?) async {
        guard canTest else { return }; busy = true; defer { busy = false }
        do { let body: [String: Any] = name.map { ["name": $0] } ?? ["all": true]; delays = try decoded(NodeDelayResponse.self, from: await g.request("network/delays", body: body)); notice = "" } catch { notice = error.localizedDescription }
    }
    private func select(_ node: ManagedNode) async {
        guard !busy else { return }; busy = true; defer { busy = false }
        do { let _ = try await g.request("network/select", body: ["name": node.name]); await load(); await g.refresh(force: true) } catch { notice = error.localizedDescription }
    }
}
struct NetworkServiceDetailsView: View {
    @EnvironmentObject var g: GatewayModel
    @State private var notice = ""
    @State private var checking = false
    var body: some View {
        Form {
            Section("服务") { LabeledContent("核心", value: "独立 Mihomo"); LabeledContent("模式", value: "热点 IPv4 自动分流"); Text("客户端无需 HTTP 代理。CPE 模式暂时阻断热点 IPv6，完整双栈、UDP/QUIC 与长期稳定性仍待验收。").font(.footnote).foregroundStyle(.secondary) }
            Section { Button(checking ? "正在检查…" : "检查核心出口") { Task { checking = true; defer { checking = false }; do { let result = try await g.request("network/check", body: [:]) as? [String: Any] ?? [:]; notice = result["passed"] as? Bool == true ? "核心出口正常" : "核心出口检查未通过" } catch { notice = error.localizedDescription } } }.disabled(checking || !g.online || g.mode != "cpe" || !g.canManageNetwork); if !notice.isEmpty { Text(notice).font(.footnote) } }
        }.navigationTitle("服务详情").navigationBarTitleDisplayMode(.inline)
    }
}
