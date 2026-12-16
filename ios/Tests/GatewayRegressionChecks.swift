import Foundation

// Runs against an isolated, explicitly simulated gateway on Mac loopback.
// Never reads the user's Keychain, contacts, real SMS or phone numbers.
final class MemoryCredentials: GatewayCredentialStore {
    var saved: SavedGateway?
    var locked = false
    let identity = String(repeating: "a", count: 64)
    init(_ value: SavedGateway?) { saved = value }
    func load() throws -> SavedGateway? { if locked { throw GatewayError.lockedCredentials }; return saved }
    func save(_ value: SavedGateway) throws { if locked { throw GatewayError.lockedCredentials }; saved = value }
    func clear() throws { saved = nil }
    func installationID() throws -> String { identity }
}
@main struct RegressionChecks {
    @MainActor static func main() async throws {
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: String]
        let saved = SavedGateway(address: config["address"]!, fingerprint: config["fingerprint"]!, token: config["token"]!)
        var checks: [String: Bool] = [:]
        let old = try JSONSerialization.data(withJSONObject: ["address": saved.address, "fingerprint": saved.fingerprint, "token": saved.token])
        checks["old_keychain_schema_decodes"] = try JSONDecoder().decode(SavedGateway.self, from: old).token == saved.token
        let memory = MemoryCredentials(saved)
        let model = GatewayModel(credentials: memory)
        checks["saved_pairing_restored"] = model.connected
        await model.refresh(force: true)
        checks["pinned_https_and_live_session"] = model.online && model.permissions.contains("network.write")
        checks["stable_identity_migrated"] = !model.deviceID.isEmpty && model.migrationNotice.isEmpty
        let firstID = model.deviceID
        model.pauseConnection()
        checks["pause_keeps_keychain_authorization"] = model.connected && model.paused && memory.saved?.token == saved.token
        await model.resumeConnection()
        checks["resume_without_pairing"] = model.online && model.deviceID == firstID
        try await model.updateAddress(saved.address)
        checks["same_gateway_address_update_reuses_authorization"] = model.online && model.deviceID == firstID && memory.saved?.token == saved.token
        let beforeAddress = model.address
        let beforeToken = memory.saved?.token
        model.importPair(URL(string: "pocketcpe://pair?address=https%3A%2F%2F127.0.0.1%3A19449&fingerprint=" + String(repeating: "b", count: 64) + "&code=0123456789abcdef")!)
        checks["scanned_qr_does_not_replace_connection"] = model.address == beforeAddress && memory.saved?.token == beforeToken
        model.cancelPairing()
        let wrongPin = try GatewayClient(address: saved.address, fingerprint: String(repeating: "b", count: 64))
        do { let _ = try await wrongPin.request("status", authorization: "Bearer " + saved.token); checks["wrong_certificate_rejected"] = false }
        catch { checks["wrong_certificate_rejected"] = true }
        let unavailable = MemoryCredentials(SavedGateway(address: "https://127.0.0.1:19449", fingerprint: saved.fingerprint, token: saved.token))
        let offline = GatewayModel(credentials: unavailable)
        await offline.refresh(force: true)
        checks["network_failure_preserves_pairing"] = offline.connected && offline.connection == .offline && unavailable.saved?.token == saved.token
        let locked = MemoryCredentials(saved); locked.locked = true
        let unlocking = GatewayModel(credentials: locked)
        checks["locked_keychain_not_treated_as_unpaired"] = unlocking.credentialIssue && locked.saved == saved
        locked.locked = false; unlocking.restoreCredentials()
        checks["unlock_restores_existing_pairing"] = unlocking.connected
        let reply = try await model.request("network/subscriptions") as? [String: Any]
        checks["subscriptions_api_available"] = reply?["items"] is [Any]
        model.forgetGateway()
        let retainedInstallation = try memory.installationID()
        checks["only_explicit_forget_clears_credentials"] = !model.connected && memory.saved == nil && retainedInstallation == String(repeating: "a", count: 64)
        checks["phone_normalization"] = normalizedNumber("+86 (138) 0000-0000") == "+8613800000000"
        var retry = ReconnectSchedule()
        let now = Date()
        for _ in 0..<20 { retry.failed(now: now) }
        checks["reconnect_backoff_bounded"] = retry.nextAttempt.timeIntervalSince(now) == 30
        retry.succeeded(); checks["reconnect_reset"] = retry.failures == 0
        let output = try JSONSerialization.data(withJSONObject: checks, options: [.prettyPrinted, .sortedKeys])
        try output.write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
        print("Gateway regression checks: \(checks.values.filter { $0 }.count)/\(checks.count) passed")
        guard checks.values.allSatisfy({ $0 }) else { throw GatewayError.message("Regression check failed; see sanitized validation JSON.") }
    }
}
