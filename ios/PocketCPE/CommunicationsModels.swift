import Foundation

struct MessageDraft: Identifiable {
    enum State: Hashable { case submitting, dispatching, sent, delivered, cancelled, completedSimulation, failed, unknown }
    let id = UUID()
    let address: String
    let text: String
    let created = Date()
    var subID: Int? = nil
    var state: State = .submitting
    var actionID: String?
    var error = ""
    static func backendState(_ value: String?) -> State {
        switch value {
        case "dispatching": return .dispatching
        case "sent": return .sent
        case "delivered": return .delivered
        case "failed": return .failed
        case "cancelled", "expired", "awaiting_local_confirmation": return .cancelled
        case "completed_simulation": return .completedSimulation
        default: return .unknown
        }
    }
    func shouldShowProgress(at date: Date) -> Bool { (state == .submitting || state == .dispatching) && date.timeIntervalSince(created) < 90 }
    mutating func applyBackend(_ row: [String: Any]) {
        if let id = row["id"] as? String { actionID = id }
        state = Self.backendState(row["state"] as? String)
        switch row["error"] as? String {
        case "system_result_timeout_do_not_retry": error = "系统未返回发送结果，可能被取消或拦截；请核对后再发送。"
        case "send_cancelled_by_system": error = "手机系统已取消发送。"
        case "dispatch_result_uncertain_do_not_retry": error = "发送结果不明，请勿重复发送。"
        default: error = ""
        }
        if state == .sent || state == .delivered { error = "" }
    }
    var statusText: String { statusText(at: Date()) }
    func statusText(at date: Date) -> String {
        if (state == .submitting || state == .dispatching) && !shouldShowProgress(at: date) { return "未收到系统发送结果，请核对后再发送" }
        switch state {
        case .submitting: return "正在发送"
        case .dispatching: return "已交给短信服务，等待回执"
        case .sent: return "已发送"
        case .delivered: return "已送达"
        case .cancelled: return "已取消或已失效"
        case .completedSimulation: return "模拟完成 · 未发送真实短信"
        case .failed: return "发送失败（部分分段可能已发送）"
        case .unknown: return "发送结果未确认，请勿重复发送"
        }
    }
}
func normalizedNumber(_ value: String) -> String { value.filter { "+0123456789*#".contains($0) } }
