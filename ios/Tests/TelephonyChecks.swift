import Foundation
@main struct TelephonyChecks {
    static func main() {
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ name: String) { precondition(value(), name); count += 1 }
        let id = "12345678-1234-1234-1234-123456789abc"
        func call(_ state: String, protected: Bool = false, other: Bool = false) -> CellularCall { CellularCall(["id": id, "state": state, "protected": protected, "owned_by_other": other])! }
        check(call("ringing").canAnswer, "ringing can answer")
        check(!call("active").canAnswer, "active cannot answer again")
        check(!call("ringing", protected: true).canAnswer, "emergency excluded")
        check(!call("ringing", other: true).canAnswer, "another device claimed")
        check(call("active").canHangup, "active can hangup")
        check(!call("disconnected").canHangup, "ended cannot hangup")
        check(!call("active", other: true).canHangup, "non-owner cannot hangup")
        check(call("active").canDTMF, "active DTMF")
        check(!call("holding").canDTMF, "holding no DTMF")
        check(CellularCall(["id": id, "state": "ringing"])!.protected, "unknown safety data fails closed")
        check(CellularCall(["id": "invalid"]) == nil, "reject invalid identity")
        check(CellularAccount(["id": "raw-iccid"]) == nil, "do not accept raw SIM identifier")
        check(CellularAccount(["id": "0123456789abcdef01234567", "label": "SIM 1"])?.label == "SIM 1", "account model")
        check(CellularHistory(["id": "1", "date_ms": 1000000, "type": 3, "duration": 0])?.label == "未接", "history uses real type")
        check(callControlNotice("call_result_unknown_do_not_retry").contains("不要重复拨号"), "uncertainty never invites retry")
        check(CellularCall(["id": id, "state": "active", "protected": false, "muted": true, "origin_action_id": "action"])?.muted == true, "actual mute state")
        check(CellularCall(["id": id, "origin_action_id": "action"])?.originActionID == "action", "outgoing origin association")
        check(voiceError("call_audio_lease_rejected").contains("没有启动采集"), "rejected lease never claimed active")
        print("Telephony models: \(count) synthetic checks passed. No calls or contacts accessed.")
    }
}
