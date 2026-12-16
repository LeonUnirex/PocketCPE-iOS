import Foundation

struct SMSArrival: Equatable {
    let id: UInt64
    let threadID: String
    let date: Date
    let incoming: Bool
    let read: Bool
    init(id: UInt64, threadID: String, date: Date, incoming: Bool = true, read: Bool = false) {
        self.id = id; self.threadID = threadID; self.date = date; self.incoming = incoming; self.read = read
    }
    init?(_ row: [String: Any]) {
        guard let raw = row["latest_message_id"] as? String, let id = UInt64(raw), id > 0,
              let thread = row["thread_id"] as? String ?? row["id"] as? String,
              thread.range(of: "^[0-9]{1,18}$", options: .regularExpression) != nil,
              let ms = row["date_ms"] as? NSNumber else { return nil }
        self.init(id: id, threadID: thread, date: Date(timeIntervalSince1970: ms.doubleValue / 1000), incoming: (row["type"] as? NSNumber)?.intValue == 1, read: row["read"] as? Bool ?? true)
    }
}
struct SMSArrivalTracker {
    private(set) var cursor: UInt64?
    init(cursor: UInt64? = nil) { self.cursor = cursor }
    mutating func ingest(_ rows: [SMSArrival], now: Date = Date()) -> [SMSArrival] {
        let latest = rows.map(\.id).max() ?? 0
        guard let previous = cursor else { cursor = latest; return [] } // Never alert for imported history.
        cursor = max(previous, latest)
        var seen = Set<UInt64>()
        return rows.filter { $0.id > previous && $0.incoming && !$0.read && $0.date >= now.addingTimeInterval(-900) && $0.date <= now.addingTimeInterval(60) && seen.insert($0.id).inserted }
            .sorted { $0.id < $1.id }
    }
}

enum SystemDialEntry {
    static func number(_ raw: String) -> String? {
        guard raw.utf8.count <= 80, raw.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "+0123456789 ()-.").contains($0) }) else { return nil }
        let value = raw.filter { "+0123456789".contains($0) }
        guard value.range(of: "^\\+?[0-9]{1,20}$", options: .regularExpression) != nil,
              !["110", "112", "119", "120", "911", "999", "000", "118", "122"].contains(value.replacingOccurrences(of: "+", with: "")) else { return nil }
        return value
    }
    static func number(from url: URL) -> String? {
        guard url.scheme == "pocketcpe", url.host == "dial", url.user == nil, url.password == nil,
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              query.filter({ $0.name == "number" }).count == 1,
              let raw = query.first(where: { $0.name == "number" })?.value else { return nil }
        return number(raw)
    }
}
