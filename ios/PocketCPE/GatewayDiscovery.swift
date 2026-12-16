import Foundation
import Darwin

@MainActor final class GatewayDiscovery: NSObject, @preconcurrency NetServiceBrowserDelegate, @preconcurrency NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var addresses: Set<String> = []
    private var fingerprint = ""
    private var continuation: CheckedContinuation<[String], Never>?
    private var timeout: Task<Void, Never>?
    override init() { super.init(); browser.delegate = self }
    func discover(fingerprint: String) async -> [String] {
        finish()
        self.fingerprint = fingerprint.lowercased()
        addresses = []; services = []
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            browser.searchForServices(ofType: "_pocketcpe._tcp.", inDomain: "local.")
            timeout = Task { try? await Task.sleep(for: .seconds(5)); if !Task.isCancelled { finish() } }
        }
    }
    func finish() {
        timeout?.cancel(); timeout = nil
        browser.stop()
        for service in services { service.stop() }
        let result = Array(addresses).sorted()
        continuation?.resume(returning: result); continuation = nil
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard services.count < 32 else { return }
        services.append(service); service.delegate = self; service.resolve(withTimeout: 4)
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) { finish() }
    func netServiceDidResolveAddress(_ sender: NetService) {
        guard (1...65535).contains(sender.port), let txt = sender.txtRecordData(),
              let announced = NetService.dictionary(fromTXTRecord: txt)["fingerprint"],
              String(data: announced, encoding: .utf8)?.lowercased() == fingerprint else { return }
        for address in sender.addresses ?? [] {
            let host: String? = address.withUnsafeBytes { bytes in
                guard bytes.count >= MemoryLayout<sockaddr>.size, let base = bytes.baseAddress else { return nil }
                let pointer = base.assumingMemoryBound(to: sockaddr.self)
                guard pointer.pointee.sa_family == AF_INET else { return nil }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(pointer, socklen_t(bytes.count), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
                return String(cString: host)
            }
            if let host, GatewayAddress.localHost(host) { addresses.insert("https://\(host):\(sender.port)") }
        }
        // Advertisements are hints only; GatewayModel still verifies the saved
        // certificate pin before sending any bearer credential to a candidate.
    }
}
