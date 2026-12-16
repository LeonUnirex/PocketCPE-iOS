import Foundation
import Security
import CryptoKit

struct SavedGateway: Codable, Equatable {
    let address: String
    let fingerprint: String
    let token: String
    var deviceID: String? = nil
}

enum GatewayError: LocalizedError {
    case message(String)
    case api(Int, String)
    case lockedCredentials
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .lockedCredentials: return "请先解锁 iPhone；已保存的配对凭据仍在。"
        case .api(_, let code): return Self.explain(code)
        }
    }
    static func explain(_ code: String) -> String {
        if code.hasPrefix("call_audio_") { return voiceError(code) }
        if code.hasPrefix("call_") || code.hasPrefix("calls_") { return callControlNotice(code) }
        let messages = [
            "pairing_required": "此设备的授权已失效或被撤销。凭据已保留，请在小米确认授权状态。",
            "permission_denied": "这台设备没有相应权限，请在小米端授予。",
            "client_identity_conflict": "此安装标识已属于另一条授权，请在小米端核对设备记录。",
            "native_communication_backend_not_connected": "真实电话服务尚未接入。",
            "invalid_or_emergency_number": "号码无效。紧急呼叫请使用原厂电话。",
            "sms_module_disabled": "请先在小米启用短信模块。",
            "sms_android_permission_required": "请在小米授予短信和电话状态权限。",
            "sms_service_not_started": "小米短信服务尚未启动，请打开小米 PocketCPE。",
            "sms_sim_unavailable": "所选 SIM 当前不可用，请重新选卡。",
            "sms_segment_limit": "内容超出本次最多10条短信分段的限制。",
            "node_delay_in_progress": "已有节点正在检测，请等待当前任务完成。",
            "cpe_not_running": "请先开启 CPE 模式。",
            "node_delay_requires_real_core": "演示模式不会伪造节点延迟。",
            "stop_cpe_and_sharing_before_subscription_change": "请先退出 CPE 并停止共享，再更换或回退订阅。",
            "subscription_update_in_progress": "已有订阅正在更新，请稍候。",
            "subscription_already_exists": "该订阅地址已经保存，请更新已有订阅。",
            "subscription_download_failed": "订阅下载失败，原有可用版本已保留。",
            "subscription_download_timeout": "订阅下载超时，原有可用版本已保留。",
            "subscription_dns_failed": "暂时无法解析订阅域名，原有配置已保留。",
            "subscription_download_rejected": "订阅服务未返回有效内容，原有配置已保留。",
            "subscription_https_url_required": "请输入完整的 HTTPS 订阅地址。",
            "subscription_public_host_required": "订阅需要使用公网 HTTPS 地址。",
            "subscription_name_required": "请输入订阅名称。",
            "subscription_core_validation_failed": "网络核心未通过配置校验，原有版本已保留。",
            "subscription_node_unsupported_or_invalid": "订阅中含暂不支持的节点参数，原有版本已保留。",
            "subscription_protocol_unsupported": "这份订阅包含暂不支持的协议，原有版本已保留。",
            "select_another_subscription_before_removing": "请先选择另一份订阅，再删除当前订阅。",
            "subscription_no_previous_version": "这份订阅尚无可恢复的上一版本。",
            "pairing_expired_or_invalid": "配对码或申请已过期，请在小米重新生成二维码。"
        ]
        return messages[code] ?? "操作未完成（\(code)）。"
    }
}

// Updating a credential never deletes the previous value first.
// The service/account names deliberately match the already installed app.
final class KeychainVault {
    let service: String
    init(service: String = "dev.pocketcpe.gateway") { self.service = service }
    func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    func read(_ account: String) throws -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let result = SecItemCopyMatching(q as CFDictionary, &value)
        if result == errSecItemNotFound { return nil }
        if result == errSecInteractionNotAllowed || result == errSecNotAvailable { throw GatewayError.lockedCredentials }
        guard result == errSecSuccess, let data = value as? Data else { throw GatewayError.message("无法读取已保存的凭据；没有清除配对。") }
        return data
    }
    func write(_ data: Data, account: String) throws {
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let result = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if result == errSecSuccess { return }
        if result == errSecItemNotFound {
            var q = query(account)
            for (k, v) in attributes { q[k] = v }
            if SecItemAdd(q as CFDictionary, nil) == errSecSuccess { return }
        }
        throw GatewayError.message("无法保存凭据；原有配对没有被删除。")
    }
    func remove(_ account: String) throws {
        let result = SecItemDelete(query(account) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw GatewayError.message("无法清除本机配对，请解锁后重试。") }
    }
}
enum Credentials {
    static let vault = KeychainVault()
    static func load() throws -> SavedGateway? {
        guard let data = try vault.read("primary") else { return nil }
        guard let value = try? JSONDecoder().decode(SavedGateway.self, from: data) else { throw GatewayError.message("保存的配对无法读取，未删除原记录。") }
        return value
    }
    static func save(_ value: SavedGateway) throws { try vault.write(JSONEncoder().encode(value), account: "primary") }
    static func clear() throws { try vault.remove("primary") }
    static func installationID() throws -> String {
        if let data = try vault.read("installation"), let id = String(data: data, encoding: .utf8), validHex(id, count: 64) { return id }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw GatewayError.message("无法生成安全设备身份。") }
        let id = bytes.map { String(format: "%02x", $0) }.joined()
        try vault.write(Data(id.utf8), account: "installation")
        return id
    }
}
func validHex(_ value: String, count: Int) -> Bool { value.count == count && value.allSatisfy { $0.isASCII && $0.isHexDigit } }

enum GatewayAddress {
    static func validate(_ address: String, fingerprint: String) throws -> URL {
        guard let c = URLComponents(string: address), c.scheme == "https", c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil, c.path.isEmpty || c.path == "/", let host = c.host,
              c.port == nil || (1...65535).contains(c.port!), validHex(fingerprint, count: 64), localHost(host), let url = c.url else {
            throw GatewayError.message("仅连接 HTTPS 局域网地址；请核对完整的 64 位证书指纹。")
        }
        return url
    }
    static func localHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h == "pocketcpe.local" || (h.hasSuffix(".local") && !h.contains("/")) { return true }
        let pieces = h.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 4, pieces.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else { return false }
        let values = pieces.compactMap { Int($0) }
        guard values.count == 4, values.allSatisfy({ (0...255).contains($0) }) else { return false }
        return values[0] == 10 || values[0] == 127 || (values[0] == 192 && values[1] == 168) || (values[0] == 172 && (16...31).contains(values[1]))
    }
}

final class PinnedSession: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    let fingerprint: String
    let host: String
    init(fingerprint: String, host: String) { self.fingerprint = fingerprint.lowercased(); self.host = host }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host == host, let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let cert = chain.first else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        let actual = SHA256.hash(data: SecCertificateCopyData(cert) as Data).map { String(format: "%02x", $0) }.joined()
        if actual == fingerprint { completionHandler(.useCredential, URLCredential(trust: trust)) }
        else { completionHandler(.cancelAuthenticationChallenge, nil) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

final class GatewayClient {
    let address: String
    let fingerprint: String
    private let session: URLSession
    init(address: String, fingerprint: String, configuration: URLSessionConfiguration? = nil) throws {
        let url = try GatewayAddress.validate(address, fingerprint: fingerprint)
        self.address = address.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.fingerprint = fingerprint.lowercased()
        let c = configuration ?? URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 10
        c.timeoutIntervalForResource = 45
        c.waitsForConnectivity = false
        c.allowsCellularAccess = false
        c.connectionProxyDictionary = [:]
        session = URLSession(configuration: c, delegate: PinnedSession(fingerprint: fingerprint, host: url.host!), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    func cancel() { session.invalidateAndCancel() }
    func request(_ path: String, body: [String: Any]? = nil, authorization: String? = nil) async throws -> Any {
        guard !path.hasPrefix("/"), !path.contains("://"), let url = URL(string: address + "/api/v1/" + path) else { throw GatewayError.message("管理请求无效。") }
        var req = URLRequest(url: url)
        req.httpMethod = body == nil ? "GET" : "POST"
        if path == "mode" || path == "network/sharing" { req.timeoutInterval = 40 }
        if path == "network/check" { req.timeoutInterval = 30 }
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let authorization { req.setValue(authorization, forHTTPHeaderField: "Authorization") }
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await session.data(for: req)
        guard data.count <= 1_048_576, let http = response as? HTTPURLResponse else { throw GatewayError.message("管理响应无效。") }
        if !(200...299).contains(http.statusCode) {
            let error = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String ?? "request_failed"
            throw GatewayError.api(http.statusCode, error)
        }
        guard let value = try? JSONSerialization.jsonObject(with: data) else { throw GatewayError.message("管理响应不是有效数据。") }
        return value
    }
}

struct ReconnectSchedule {
    var failures = 0
    var nextAttempt = Date.distantPast
    mutating func failed(now: Date = Date()) { failures = min(failures + 1, 6); nextAttempt = now.addingTimeInterval(min(30, pow(2, Double(failures)))) }
    mutating func succeeded() { failures = 0; nextAttempt = .distantPast }
}

protocol GatewayCredentialStore {
    func load() throws -> SavedGateway?
    func save(_ value: SavedGateway) throws
    func clear() throws
    func installationID() throws -> String
}
struct DeviceCredentialStore: GatewayCredentialStore {
    func load() throws -> SavedGateway? { try Credentials.load() }
    func save(_ value: SavedGateway) throws { try Credentials.save(value) }
    func clear() throws { try Credentials.clear() }
    func installationID() throws -> String { try Credentials.installationID() }
}
