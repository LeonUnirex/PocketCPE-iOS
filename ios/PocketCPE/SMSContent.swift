import Foundation

/// Local presentation only. No message content or detected tokens are persisted.
struct SMSContentLink {
    enum Kind: Equatable { case code(String), website(URL) }
    let range: NSRange
    let kind: Kind
}
func smsContentLinks(_ text: String) -> [SMSContentLink] {
    let whole = NSRange(text.startIndex..<text.endIndex, in: text)
    let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    var result = (detector?.matches(in: text, range: whole) ?? []).compactMap { match -> SMSContentLink? in
        guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return SMSContentLink(range: match.range, kind: .website(url))
    }
    let codes = try? NSRegularExpression(pattern: #"(?<![A-Za-z\p{N}_])[0-9]{6}(?![A-Za-z\p{N}_])|(?<![A-Za-z\p{N}_])[0-9]{4}(?![A-Za-z\p{N}_])"#)
    for match in codes?.matches(in: text, range: whole) ?? [] {
        guard !result.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }), let range = Range(match.range, in: text) else { continue }
        result.append(SMSContentLink(range: match.range, kind: .code(String(text[range]))))
    }
    return result.sorted { $0.range.location < $1.range.location }
}
