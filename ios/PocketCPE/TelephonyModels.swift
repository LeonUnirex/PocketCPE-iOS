import Foundation

struct CellularAccount: Identifiable {
    let id: String
    let label: String
    init?(_ row: [String: Any]) {
        guard let id = row["id"] as? String, id.range(of: "^[a-f0-9]{24}$", options: .regularExpression) != nil else { return nil }
        self.id = id; label = row["label"] as? String ?? "SIM"
    }
}
struct CellularCall: Identifiable {
    let id: String
    let number: String
    let state: String
    let protected: Bool
    let ownedByOther: Bool
    let incoming: Bool
    let originActionID: String?
    let muted: Bool?
    let connected: Date?
    init?(_ row: [String: Any]) {
        guard let id = row["id"] as? String, UUID(uuidString: id) != nil else { return nil }
        self.id = id; number = row["number"] as? String ?? "隐藏号码"
        state = row["state"] as? String ?? "unknown"
        protected = row["protected"] as? Bool ?? true
        ownedByOther = row["owned_by_other"] as? Bool ?? false
        incoming = row["direction"] as? String == "incoming"
        originActionID = row["origin_action_id"] as? String; muted = row["muted"] as? Bool
        connected = (row["connected_ms"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
    }
    var label: String { ["ringing": "来电", "dialing": "正在拨号", "connecting": "正在连接", "active": "通话中", "holding": "通话保持", "disconnecting": "正在挂断", "disconnected": "已挂断", "selecting_account": "等待选择 SIM"][state] ?? "状态待确认" }
    var canAnswer: Bool { !protected && !ownedByOther && state == "ringing" }
    var canHangup: Bool { !protected && !ownedByOther && ["dialing", "connecting", "active", "holding", "selecting_account"].contains(state) }
    var canDTMF: Bool { !protected && !ownedByOther && state == "active" }
}
struct CellularHistory: Identifiable {
    let id: String
    let number: String
    let date: Date?
    let duration: Int
    let type: Int
    init?(_ row: [String: Any]) {
        guard let id = row["id"] as? String else { return nil }; self.id = id
        number = row["number"] as? String ?? "隐藏号码"; date = (row["date_ms"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        duration = (row["duration"] as? NSNumber)?.intValue ?? 0; type = (row["type"] as? NSNumber)?.intValue ?? 0
    }
    var label: String { [1: "呼入", 2: "呼出", 3: "未接", 5: "已拒接", 6: "已拦截"][type] ?? "通话" }
}
func callControlNotice(_ code: String) -> String {
    switch code {
    case "calls_module_disabled", "disabled": return "请在小米 PocketCPE 的蜂窝电话页面授权并启用电话模块。"
    case "permission_denied": return "请在小米为此 iPhone 单独授予查看电话及电话控制权限。"
    case "permission_required", "calls_not_ready", "calls_android_permission_required": return "小米的电话权限或控制入口尚未启用。"
    case "call_owned_by_other_device": return "另一台授权设备已接听此通话。"
    case "call_not_ringing", "call_no_longer_exists": return "来电状态已变化，请查看最新状态。"
    case "call_history_full": return "电话防重复记录已满，请使用小米原厂电话处理；短信功能不受影响。"
    case "call_outgoing_pending": return "正在确认上一通拨号，请先查看小米状态，不要重复拨号。"
    case "call_control_pending": return "上一条指令正在等待系统状态，请勿重复操作。"
    case "another_call_in_progress": return "小米已有通话，本版不自动发起第二通电话。"
    case "emergency_or_unidentified_call", "invalid_or_emergency_number": return "此号码或通话请使用小米原厂电话处理。"
    case "call_main_thread_timeout", "call_result_unknown_do_not_retry", "calls_backend_not_connected", "result_unknown": return "操作结果未确认。请查看小米及通话状态，不要重复拨号。"
    default: return "电话入口暂不可用；请检查小米上的模块与权限。"
    }
}


func voiceError(_ code: String) -> String {
    switch code {
    case "call_audio_lease_rejected", "call_audio_lease_unavailable": return "音频授权或真实通话状态校验未通过；没有启动采集。"
    case "call_audio_module_disabled": return "请在小米“蜂窝电话控制与授权”中启用实验通话音频。"
    case "call_audio_vendor_stream_unavailable", "call_audio_native_stopped": return "原厂音频通道没有成功打开，不能宣称双向音频已可用。请检查小米通话状态。"
    case "call_audio_local_disabled", "call_audio_local_emergency_stop": return "小米已停止音频模块，声音转回小米。"
    case "call_audio_call_changed", "call_audio_call_ended": return "原通话已结束、保持或切换，音频已停止。"
    default: return "音频连接已停止。小米可能仍在通话，请核对实际状态。"
    }
}
