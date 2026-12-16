import Foundation
import Combine

@MainActor final class CellularPhoneModel: ObservableObject {
    @Published var callsObserved = false
    @Published var calls: [CellularCall] = []
    @Published var accounts: [CellularAccount] = []
    @Published var recent: [CellularHistory] = []
    @Published var selectedAccount: String?
    @Published var ready = false
    @Published var audioAvailable = false
    @Published var lastDialActionID: String?
    @Published var submitting = false
    @Published var notice = ""
    private var refreshing = false
    private var gatewayIdentity = ""
    private var lastSetup = Date.distantPast
    private var lastPermissionCheck = Date.distantPast
    func clear() { audioAvailable = false; lastDialActionID = nil; callsObserved = false; calls = []; accounts = []; recent = []; selectedAccount = nil; ready = false; gatewayIdentity = ""; lastSetup = .distantPast; lastPermissionCheck = .distantPast }
    func refresh(_ g: GatewayModel, history: Bool = false) async {
        guard g.online, g.foreground else { clear(); return }; guard !refreshing else { return }; refreshing = true; defer { refreshing = false }
        if gatewayIdentity != g.fingerprint { clear(); gatewayIdentity = g.fingerprint }
        callsObserved = false
        do {
            if history || Date().timeIntervalSince(lastPermissionCheck) > 10 { try await g.refreshSMSPermissions(); lastPermissionCheck = Date() }
            guard g.permissions.contains("calls.read"), g.permissions.contains("calls.authorized") else { calls = []; accounts = []; recent = []; ready = false; notice = callControlNotice("permission_denied"); return }
            if Date().timeIntervalSince(lastSetup) > 12 || history {
                let status = try await g.request("calls/status") as? [String: Any] ?? [:]
                audioAvailable = status["audio_enabled"] as? Bool ?? false
                ready = status["state"] as? String == "available" && g.permissions.contains("calls.control")
                guard status["enabled"] as? Bool == true else { calls = []; accounts = []; recent = []; ready = false; notice = callControlNotice(status["state"] as? String ?? "disabled"); return }
                let accountReply = try await g.request("calls/accounts") as? [String: Any] ?? [:]
                accounts = (accountReply["items"] as? [[String: Any]] ?? []).compactMap(CellularAccount.init)
                if !accounts.contains(where: { $0.id == selectedAccount }) { selectedAccount = accounts.count == 1 ? accounts[0].id : nil }
                lastSetup = Date()
            }
            let live = try await g.request("calls/live") as? [String: Any] ?? [:]
            if let code = live["error"] as? String { throw GatewayError.message(callControlNotice(code)) }
            callsObserved = live["state"] as? String == "available"
            calls = (live["items"] as? [[String: Any]] ?? []).compactMap(CellularCall.init)
            notice = ready ? "小米蜂窝线路已连接" : "已连接电话入口；拨号及控制权限尚未就绪。"
            if history {
                let value = try await g.request("calls/recent") as? [String: Any] ?? [:]
                recent = (value["items"] as? [[String: Any]] ?? []).compactMap(CellularHistory.init)
                if value["error"] != nil { notice = "通话记录未获小米系统授权；其他电话功能不受影响。" }
            }
        } catch { calls = []; ready = false; notice = error.localizedDescription }
    }
    func perform(_ kind: String, g: GatewayModel, number: String = "", callID: String? = nil, tone: String? = nil, muted: Bool? = nil, accountID: String? = nil) async {
        guard ready, !submitting, gatewayIdentity == g.fingerprint else { return }; submitting = true; defer { submitting = false }
        var params: [String: Any] = ["confirmed": true, "request_id": UUID().uuidString]
        if kind == "call.dial" { guard let chosen = accountID ?? selectedAccount, accounts.contains(where: { $0.id == chosen }) else { notice = "SIM 已变化，请重新选择后确认拨号。"; return }; params["number"] = number; params["account_id"] = chosen }
        if let muted { params["muted"] = muted };
        if let callID { params["call_id"] = callID }; if let tone { params["tone"] = tone }
        do {
            let reply = try await g.request("actions", body: ["kind": kind, "parameters": params]) as? [String: Any] ?? [:]
            if kind == "call.dial", reply["state"] as? String == "command_submitted" { lastDialActionID = reply["id"] as? String }
            let submitted = reply["state"] as? String == "command_submitted"
            let outcome = submitted ? "指令已提交，正在等待小米真实状态；声音在小米。" : callControlNotice(reply["error"] as? String ?? "result_unknown")
            await refresh(g); notice = outcome
        } catch { notice = "操作结果未确认：\(error.localizedDescription) 请先查看小米，不要重复拨号。" }
    }
}
