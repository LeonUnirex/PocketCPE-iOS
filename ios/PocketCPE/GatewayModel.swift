import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

func defaultClientName() -> String {
#if canImport(UIKit)
return UIDevice.current.name
#else
return "PocketCPE test client"
#endif
}

struct RatePoint: Identifiable { let id = UUID(); let time = Date(); let down: Double; let up: Double }
enum GatewayConnection: String {
    case connecting, online, offline, paused, unauthorized, locked
    var title: String { switch self {
    case .connecting: return "正在连接"
    case .online: return "已连接"
    case .offline: return "连接中断 · 配对已保留"
    case .paused: return "已暂停 · 配对已保留"
    case .unauthorized: return "需要检查设备授权"
    case .locked: return "等待解锁读取凭据"
    } }
}
@MainActor final class GatewayModel: ObservableObject {
    @Published var selectedTab = 0
    @Published var requestedDialNumber = ""
    @Published var smsLoadSucceeded = false
    private var loadingSMS = false
    @Published var address = ""
    @Published var fingerprint = ""
    @Published var pairAddress = ""
    @Published var pairFingerprint = ""
    @Published var code = ""
    @Published var name = defaultClientName()
    @Published var connected = false // Saved authorization, independent of reachability.
    @Published var connection: GatewayConnection = .connecting
    @Published var busy = false
    @Published var message = ""
    @Published var migrationNotice = ""
    @Published var showPairing = false
    @Published var credentialIssue = false
    @Published var status: [String: Any] = [:]
    @Published var history: [RatePoint] = []
    @Published var sms: [[String: Any]] = []
    private var smsRevision: Int64 = -1
    @Published var devices: [[String: Any]] = []
    @Published var sectionNotice = ""
    @Published var permissions: [String] = []
    @Published var deviceID = ""
    @Published var lastUpdated: Date?
    @Published var foreground = true { didSet { if !foreground { discovery.finish() } } }
    @Published var draftMessages: [MessageDraft] = []
    private var token = ""
    private var client: GatewayClient?
    private var pairingClient: GatewayClient?
    private var schedule = ReconnectSchedule()
    private var refreshing = false
    private var generation = 0
    private var pairAttempt = 0
    private var identityChecked = false
    private var identityRetry = Date.distantPast
    private var lastDiscovery = Date.distantPast
    private let discovery = GatewayDiscovery()

    private let credentials: any GatewayCredentialStore
    init(credentials: any GatewayCredentialStore = DeviceCredentialStore()) { self.credentials = credentials; restoreCredentials() }
    var simulation: Bool { status["simulation"] as? Bool ?? false }
    var mode: String { status["mode"] as? String ?? "unknown" }
    var modeLabel: String { status["mode_label"] as? String ?? (mode == "phone" ? "Phone" : mode == "cpe" ? "CPE" : "等待连接") }
    var metrics: [String: Any] { status["metrics"] as? [String: Any] ?? [:] }
    var capabilities: [String: Any] { status["capabilities"] as? [String: Any] ?? [:] }
    var online: Bool { connection == .online }
    var paused: Bool { connection == .paused }
    var canManageNetwork: Bool { permissions.contains("network.write") }
    var smsReady: Bool { online && (simulation || capabilities["sms"] as? String == "available") && permissions.contains("sms.send") }
    var callsReady: Bool { online && (simulation || capabilities["telephony_control"] as? String == "available") && permissions.contains("calls.control") && permissions.contains("calls.authorized") }
    func number(_ key: String) -> Double? { (metrics[key] as? NSNumber)?.doubleValue }
    func restoreCredentials() {
        guard token.isEmpty else { return }
        do {
            guard let saved = try credentials.load() else { credentialIssue = false; return }
            let next = try GatewayClient(address: saved.address, fingerprint: saved.fingerprint)
            address = saved.address; fingerprint = saved.fingerprint; token = saved.token; deviceID = saved.deviceID ?? ""
            client = next; connected = true; credentialIssue = false; connection = .connecting
        } catch {
            credentialIssue = true; connection = .locked; message = error.localizedDescription
        }
    }
    func request(_ path: String, body: [String: Any]? = nil, authorization: String? = nil) async throws -> Any {
        guard !paused, let client, !token.isEmpty else { throw GatewayError.message(paused ? "连接已暂停，请先恢复连接。" : "尚未配置连接。") }
        return try await client.request(path, body: body, authorization: authorization ?? "Bearer " + token)
    }
    func importPair(_ uri: URL) {
        guard uri.scheme == "pocketcpe", uri.host == "pair", let c = URLComponents(url: uri, resolvingAgainstBaseURL: false) else { return }
        let q = c.queryItems ?? []
        let candidate = q.first { $0.name == "address" }?.value ?? ""
        let pin = q.first { $0.name == "fingerprint" }?.value ?? ""
        guard (try? GatewayAddress.validate(candidate, fingerprint: pin)) != nil else { message = "二维码中的地址或证书指纹无效。"; return }
        pairAddress = candidate; pairFingerprint = pin; code = q.first { $0.name == "code" }?.value ?? ""
        message = "请核对小米显示的证书指纹，再申请配对。"
        if connected { showPairing = true }
    }
    func pair() async {
        guard !busy else { return }
        busy = true; pairAttempt += 1; let attempt = pairAttempt
        defer { if pairAttempt == attempt { busy = false } }
        do {
            guard validHex(code, count: 16) else { throw GatewayError.message("请输入 16 位配对码，或重新扫描二维码。") }
            let target = try GatewayClient(address: pairAddress, fingerprint: pairFingerprint)
            pairingClient?.cancel(); pairingClient = target
            let installation = try credentials.installationID()
            let requestedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !requestedName.isEmpty, requestedName.utf8.count <= 64 else { throw GatewayError.message("设备名称需为 1–64 字节。") }
            message = "正在申请…"
            guard let result = try await target.request("pair", body: ["code": code, "name": requestedName, "client_id": installation]) as? [String: Any],
                  let id = result["id"] as? String, let receipt = result["receipt"] as? String else { throw GatewayError.message("配对响应无效。") }
            message = "请在小米本地批准这台设备并选择权限。"
            for _ in 0..<85 {
                try await Task.sleep(for: .seconds(2))
                guard attempt == pairAttempt, !Task.isCancelled else { return }
                let value = try await target.request("pair/result?id=" + id, authorization: "Pairing " + receipt) as? [String: Any] ?? [:]
                if let newToken = value["token"] as? String {
                    guard newToken.count == 64, validHex(newToken, count: 64), attempt == pairAttempt else { throw GatewayError.message("配对凭据无效。") }
                    let saved = SavedGateway(address: pairAddress, fingerprint: pairFingerprint.lowercased(), token: newToken, deviceID: value["device_id"] as? String)
                    try credentials.save(saved)
                    generation += 1; client?.cancel(); client = target; pairingClient = nil
                    address = saved.address; fingerprint = saved.fingerprint; token = saved.token; deviceID = saved.deviceID ?? ""
                    connected = true; connection = .connecting; credentialIssue = false; identityChecked = false; schedule.succeeded(); code = ""; showPairing = false
                    await refresh(force: true)
                    return
                }
            }
            throw GatewayError.message("配对申请已超时；原有配对仍保留。")
        } catch { if attempt == pairAttempt { message = error.localizedDescription } }
    }
    func cancelPairing() { pairAttempt += 1; pairingClient?.cancel(); pairingClient = nil; busy = false; showPairing = false }
    func refresh(force: Bool = false) async {
        guard connected, foreground, !paused, !refreshing, force || Date() >= schedule.nextAttempt else { return }
        refreshing = true; let current = generation
        defer { refreshing = false }
        do {
            guard let value = try await request("status") as? [String: Any], current == generation else { return }
            acceptStatus(value)
            if !identityChecked, Date() >= identityRetry { await bindExistingIdentity(expectedGeneration: current) }
        } catch {
            guard current == generation, !paused else { return }
            if case GatewayError.api(401, _) = error { connection = .unauthorized; message = error.localizedDescription; schedule.failed(); return }
            if (error as? URLError)?.code == .cancelled { return }
            connection = .offline; message = "无法连接小米，配对和授权已保留。"; schedule.failed()
            if foreground, schedule.failures >= 2, Date().timeIntervalSince(lastDiscovery) > 30 { await rediscover(expectedGeneration: current) }
        }
    }
    private func acceptStatus(_ value: [String: Any]) {
        status = value; connection = .online; lastUpdated = Date(); message = ""; schedule.succeeded()
        if let down = number("download_bps"), let up = number("upload_bps") { history.append(RatePoint(down: down, up: up)); history = Array(history.suffix(45)) }
    }
    private func bindExistingIdentity(expectedGeneration: Int) async {
        identityChecked = true
        do {
            let session = try await request("session") as? [String: Any] ?? [:]
            guard expectedGeneration == generation else { return }
            permissions = session["permissions"] as? [String] ?? []
            deviceID = session["device_id"] as? String ?? deviceID
            let id = try credentials.installationID()
            let _ = try await request("session/identity", body: ["client_id": id])
            guard expectedGeneration == generation else { return }
            try credentials.save(SavedGateway(address: address, fingerprint: fingerprint, token: token, deviceID: deviceID))
            migrationNotice = ""
        } catch GatewayError.api(404, _) { migrationNotice = "小米后台需更新身份恢复接口；当前连接和授权仍保留。" }
        catch { migrationNotice = error.localizedDescription; identityChecked = false; identityRetry = Date().addingTimeInterval(30) }
    }
    private func rediscover(expectedGeneration: Int) async {
        lastDiscovery = Date()
        let pin = fingerprint
        let candidates = await discovery.discover(fingerprint: pin)
        for candidate in candidates where candidate != address {
            guard foreground, generation == expectedGeneration, !paused else { return }
            do {
                let next = try GatewayClient(address: candidate, fingerprint: pin)
                let value = try await next.request("status", authorization: "Bearer " + token) as? [String: Any] ?? [:]
                guard generation == expectedGeneration, value["product"] as? String == "PocketCPE" else { next.cancel(); continue }
                try credentials.save(SavedGateway(address: candidate, fingerprint: pin, token: token, deviceID: deviceID))
                client?.cancel(); client = next; address = candidate; acceptStatus(value); return
            } catch { continue }
        }
    }
    func updateAddress(_ candidate: String) async throws {
        guard connected else { throw GatewayError.message("请先配对网关。") }
        let expected = generation
        let next = try GatewayClient(address: candidate, fingerprint: fingerprint)
        let value = try await next.request("status", authorization: "Bearer " + token) as? [String: Any] ?? [:]
        guard expected == generation, value["product"] as? String == "PocketCPE" else { next.cancel(); throw GatewayError.message("地址不是已配对的 PocketCPE。") }
        try credentials.save(SavedGateway(address: candidate, fingerprint: fingerprint, token: token, deviceID: deviceID))
        generation += 1; client?.cancel(); client = next; address = candidate; identityChecked = false; acceptStatus(value)
    }
    func pauseConnection() { generation += 1; discovery.finish(); client?.cancel(); client = nil; connection = .paused; message = "已暂停连接，授权与配对仍保存在此 iPhone。" }
    func resumeConnection() async {
        do { client = try GatewayClient(address: address, fingerprint: fingerprint); connection = .connecting; identityChecked = false; schedule.succeeded(); await refresh(force: true) }
        catch { message = error.localizedDescription }
    }
    func disconnect() { pauseConnection() } // Old callers now preserve credentials.
    func forgetGateway() {
        do {
            try credentials.clear(); generation += 1; cancelPairing(); discovery.finish(); client?.cancel(); client = nil; token = ""; connected = false; credentialIssue = false
            address = ""; fingerprint = ""; deviceID = ""; permissions = []; smsLoadSucceeded = false; requestedDialNumber = ""; selectedTab = 0; status = [:]; history = []; sms = []; devices = []; draftMessages = []; message = ""; migrationNotice = ""
        } catch { message = error.localizedDescription }
    }
    func toggleMode() async { busy = true; defer { busy = false }; do { if let value = try await request("mode", body: ["enabled": mode != "cpe"]) as? [String: Any] { acceptStatus(value) } } catch { message = error.localizedDescription } }
    func refreshSMSPermissions() async throws {
        let session = try await request("session") as? [String: Any] ?? [:]
        let next = session["permissions"] as? [String] ?? []
        if next != permissions { sms = []; smsRevision = -1 }
        permissions = next
    }
    func loadSMS() async {
        guard !loadingSMS else { return }; loadingSMS = true; defer { loadingSMS = false }
        do {
            try await refreshSMSPermissions()
            let r = try await request("sms/threads?revision=\(smsRevision)") as? [String: Any] ?? [:]
            if r["not_modified"] as? Bool != true { sms = r["items"] as? [[String: Any]] ?? [] }
            smsRevision = (r["revision"] as? NSNumber)?.int64Value ?? -1
            smsLoadSucceeded = true
            sectionNotice = r["reason"] as? String ?? (simulation ? "模拟短信；未读取真实 SIM 短信。" : "")
        } catch { sms = []; smsRevision = -1; smsLoadSucceeded = false; sectionNotice = error.localizedDescription }
    }
    func submit(kind: String, number: String, text: String = "", subID: Int? = nil, requestID: String? = nil) async throws -> [String: Any] {
        if !simulation && kind != "sms.send" { throw GatewayError.message("真实电话服务尚未接入。") }
        var parameters: [String: Any] = ["number": number, "text": text]
        if let subID { parameters["sub_id"] = subID }
        if let requestID { parameters["request_id"] = requestID }
        return try await request("actions", body: ["kind": kind, "parameters": parameters]) as? [String: Any] ?? [:]
    }
    func send(kind: String, number: String, text: String = "") async { busy = true; defer { busy = false }; do { let action = try await submit(kind: kind, number: number, text: text); message = simulation ? "模拟请求已发送，未发起真实通信。" : { var draft = MessageDraft(address: number, text: text); draft.state = MessageDraft.backendState(action["state"] as? String); return draft.statusText }() } catch { message = error.localizedDescription } }
    func loadDevices() async { do { devices = try await request("devices") as? [[String: Any]] ?? []; sectionNotice = "" } catch { sectionNotice = error.localizedDescription } }
    func revoke(_ id: String) async { do { let _ = try await request("devices/revoke", body: ["id": id]); await loadDevices() } catch { message = error.localizedDescription } }
}
