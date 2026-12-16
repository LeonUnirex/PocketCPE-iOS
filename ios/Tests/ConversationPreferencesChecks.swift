import Foundation

@main struct ConversationPreferencesChecks {
    @MainActor static func main() throws {
        let suite = "PocketCPE.SyntheticConversationTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            precondition(value(), message); count += 1
        }
        let p = ConversationPreferences(defaults: defaults)
        let local = "13800138000", international = "+86 138-0013-8000"
        check(contactPhoneKey(local) == contactPhoneKey(international), "CN mobile formats")
        check(contactPhoneKey("0086 13800138000") == contactPhoneKey(local), "international dial prefix")
        check(contactPhoneKey("１３８００１３８０００") == contactPhoneKey(local), "full width digits")
        check(contactPhoneKey("+1 202 555 0100") != contactPhoneKey("5550100"), "no suffix matching")
        check(contactPhoneKey("106900") != contactPhoneKey("+86106900"), "no short-code equivalence")
        check(contactPhoneKey("BANK123") != contactPhoneKey("123"), "sender identifiers")
        try p.rename(gateway: "AAA", address: local, name: " 测试会话 ")
        check(p.alias(gateway: "aaa", address: international) == "测试会话", "alias normalized")
        check(p.alias(gateway: "bbb", address: local) == nil, "gateway isolation")
        check(ConversationPreferences(defaults: defaults).alias(gateway: "aaa", address: local) == "测试会话", "alias persists")
        do { try p.rename(gateway: "aaa", address: local, name: String(repeating: "a", count: 81)); preconditionFailure("long alias accepted") } catch { count += 1 }
        do { try p.rename(gateway: "aaa", address: local, name: "a\nb"); preconditionFailure("control accepted") } catch { count += 1 }
        try p.rename(gateway: "aaa", address: local, name: " ")
        check(p.alias(gateway: "aaa", address: local) == nil, "reset alias")
        let date = Date(timeIntervalSince1970: 1000)
        p.trash(gateway: "aaa", threadID: "7", address: local, latestMessageAt: date)
        check(p.isDeleted(gateway: "AAA", threadID: "7", latestMessageAt: date), "trash hides unchanged conversation")
        check(!p.isDeleted(gateway: "bbb", threadID: "7", latestMessageAt: date), "trash namespace")
        check(ConversationPreferences(defaults: defaults).isDeleted(gateway: "aaa", threadID: "7", latestMessageAt: date), "trash persists")
        p.revealNewMessages(gateway: "aaa", latest: [:])
        check(p.recentlyDeleted(gateway: "aaa").count == 1, "transient empty response preserves trash")
        p.restore(p.recentlyDeleted(gateway: "aaa")[0])
        check(!p.isDeleted(gateway: "aaa", threadID: "7", latestMessageAt: date), "restore")
        p.trash(gateway: "aaa", threadID: "7", address: local, latestMessageAt: date)
        check(!p.isDeleted(gateway: "aaa", threadID: "7", latestMessageAt: date.addingTimeInterval(1)), "new message visible")
        p.revealNewMessages(gateway: "aaa", latest: ["7": date.addingTimeInterval(1)])
        check(p.recentlyDeleted(gateway: "aaa").isEmpty, "new message clears tombstone")
        p.trash(gateway: "aaa", threadID: "7", address: local, latestMessageAt: date)
        p.trash(gateway: "bbb", threadID: "7", address: local, latestMessageAt: date)
        p.restoreAll(gateway: "aaa")
        check(p.recentlyDeleted(gateway: "aaa").isEmpty && p.recentlyDeleted(gateway: "bbb").count == 1, "restore all scope")
        p.hideMessage(gateway: "aaa", messageID: "101")
        check(p.isMessageHidden(gateway: "AAA", messageID: "101"), "single message hidden")
        check(!p.isMessageHidden(gateway: "bbb", messageID: "101"), "hidden message gateway isolation")
        check(!p.isMessageHidden(gateway: "aaa", messageID: "102"), "other message retained")
        check(ConversationPreferences(defaults: defaults).isMessageHidden(gateway: "aaa", messageID: "101"), "single message deletion persists")
        p.hideMessage(gateway: "aaa", messageID: "102")
        p.restoreMessages(gateway: "aaa", messageIDs: ["101"])
        check(!p.isMessageHidden(gateway: "aaa", messageID: "101") && p.isMessageHidden(gateway: "aaa", messageID: "102"), "restore only selected message")
        check(ConversationPreferences(defaults: defaults).isMessageHidden(gateway: "aaa", messageID: "102"), "unrelated tombstone retained")
        // The previous version did not have a hiddenMessages field.
        var legacy = try JSONSerialization.jsonObject(with: defaults.data(forKey: "pocketcpe.sms.presentation.v1")!) as! [String: Any]
        legacy.removeValue(forKey: "hiddenMessages")
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "pocketcpe.sms.presentation.v1")
        let migrated = ConversationPreferences(defaults: defaults)
        check(!migrated.isMessageHidden(gateway: "aaa", messageID: "101"), "old settings decode without data reset")
        check(migrated.recentlyDeleted(gateway: "bbb").count == 1, "migration preserves existing recently-deleted entries")
        print("Conversation preferences: \(count) synthetic checks passed. No device data accessed.")
    }
}
