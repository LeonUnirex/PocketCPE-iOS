import Foundation
import Combine
import CryptoKit

// Never match arbitrary trailing digits: short codes and foreign numbers must
// not inherit another person's name/photo. Only the complete +86 mobile form
// has a deliberately supported local-number equivalent.
func contactPhoneKey(_ raw: String) -> String {
    let value = (raw.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? raw).trimmingCharacters(in: .whitespacesAndNewlines)
    let allowed = CharacterSet(charactersIn: "+0123456789()-. \u{00a0}").union(.whitespaces)
    guard value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return "sender:" + value.lowercased() }
    var number = value.filter { "+0123456789".contains($0) }
    if number.hasPrefix("00") { number = "+" + number.dropFirst(2) }
    if number.range(of: "^\\+861[3-9][0-9]{9}$", options: .regularExpression) != nil { number = String(number.dropFirst(3)) }
    return "phone:" + number
}

struct DeletedConversation: Codable, Identifiable, Equatable {
    let id: String
    let gateway: String
    let threadID: String
    let address: String
    let deletedAt: Date
    let latestMessageAt: Date?
}

@MainActor final class ConversationPreferences: ObservableObject {
    @Published private(set) var aliases: [String: String] = [:]
    @Published private(set) var deleted: [String: DeletedConversation] = [:]
    @Published private(set) var hiddenMessages: [String: Set<String>] = [:]
    private let defaults: UserDefaults
    private let storageKey = "pocketcpe.sms.presentation.v1"
    private struct State: Codable { var aliases: [String: String]; var deleted: [String: DeletedConversation]; var hiddenMessages: [String: Set<String>]? }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey), let state = try? JSONDecoder().decode(State.self, from: data) { aliases = state.aliases; deleted = state.deleted; hiddenMessages = state.hiddenMessages ?? [:] }
    }
    private func key(_ gateway: String, _ identity: String) -> String { SHA256.hash(data: Data((gateway.lowercased() + "|" + identity).utf8)).map { String(format: "%02x", $0) }.joined() }
    private func save() { if let data = try? JSONEncoder().encode(State(aliases: aliases, deleted: deleted, hiddenMessages: hiddenMessages)) { defaults.set(data, forKey: storageKey) } }
    func hideMessage(gateway: String, messageID: String) {
        let scope = key(gateway, "messages")
        hiddenMessages[scope, default: []].insert(key(gateway, "message:" + messageID)); save()
    }
    func isMessageHidden(gateway: String, messageID: String) -> Bool {
        hiddenMessages[key(gateway, "messages")]?.contains(key(gateway, "message:" + messageID)) == true
    }
    func restoreMessages(gateway: String, messageIDs: [String]) {
        let scope = key(gateway, "messages")
        for id in messageIDs { hiddenMessages[scope]?.remove(key(gateway, "message:" + id)) }; save()
    }
    func alias(gateway: String, address: String) -> String? { aliases[key(gateway, contactPhoneKey(address))] }
    func rename(gateway: String, address: String, name: String) throws {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= 80, !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw NSError(domain: "PocketCPE", code: 1, userInfo: [NSLocalizedDescriptionKey: "会话名称最多80个字，不能包含换行或控制字符。"] ) }
        let id = key(gateway, contactPhoneKey(address))
        if value.isEmpty { aliases.removeValue(forKey: id) } else { aliases[id] = value }
        save()
    }
    func trash(gateway: String, threadID: String, address: String, latestMessageAt: Date?) {
        let id = key(gateway, "thread:" + threadID)
        deleted[id] = DeletedConversation(id: id, gateway: gateway.lowercased(), threadID: threadID, address: address, deletedAt: Date(), latestMessageAt: latestMessageAt)
        save()
    }
    func isDeleted(gateway: String, threadID: String, latestMessageAt: Date?) -> Bool {
        guard let entry = deleted[key(gateway, "thread:" + threadID)] else { return false }
        if let newest = latestMessageAt, let previous = entry.latestMessageAt, newest > previous { return false }
        return true
    }
    func restore(_ entry: DeletedConversation) { deleted.removeValue(forKey: entry.id); save() }
    func restoreAll(gateway: String) { deleted = deleted.filter { $0.value.gateway != gateway.lowercased() }; save() }
    func recentlyDeleted(gateway: String) -> [DeletedConversation] { deleted.values.filter { $0.gateway == gateway.lowercased() }.sorted { $0.deletedAt > $1.deletedAt } }
    func revealNewMessages(gateway: String, latest: [String: Date]) {
        let ids = deleted.values.filter { entry in entry.gateway == gateway.lowercased() && latest[entry.threadID].map { date in entry.latestMessageAt.map { date > $0 } ?? false } == true }.map(\.id)
        guard !ids.isEmpty else { return }; for id in ids { deleted.removeValue(forKey: id) }; save()
    }
}
