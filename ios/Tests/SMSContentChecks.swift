import Foundation
@main struct SMSContentChecks {
    static func main() {
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ name: String) { precondition(value(), name); count += 1 }
        func codes(_ text: String) -> [String] { smsContentLinks(text).compactMap { if case .code(let value) = $0.kind { return value }; return nil } }
        func urls(_ text: String) -> [URL] { smsContentLinks(text).compactMap { if case .website(let value) = $0.kind { return value }; return nil } }
        check(codes("验证码1234，请勿告知他人") == ["1234"], "Chinese adjacency")
        check(codes("Your code is 123456.") == ["123456"], "6 digits")
        check(codes("1234 654321") == ["1234", "654321"], "multiple tokens")
        check(codes("123 12345 1234567 13800138000").isEmpty, "no fragments of longer numbers")
        check(codes("A1234 Z123456 ABC_1234").isEmpty, "no identifier fragments")
        check(codes("https://example.com/123456?q=1234").isEmpty, "URL wins over code")
        check(urls("访问 https://example.com/path?q=hello").count == 1, "HTTPS URL")
        check(urls("http://example.org/test").first?.scheme == "http", "HTTP URL")
        check(urls("www.example.com").count == 1, "bare www URL")
        check(urls("mailto:test@example.com tel:123456 ftp://example.com").isEmpty, "do not open arbitrary schemes")
        let emoji = "🔐验证码123456，网址https://example.com/1234"
        let results = smsContentLinks(emoji)
        check(results.count == 2, "emoji text with mixed tokens")
        check((emoji as NSString).substring(with: results[0].range) == "123456", "UTF16 range")
        check(codes("验证码１２３４").isEmpty, "ASCII-only code policy")
        check(smsContentLinks("").isEmpty, "empty input")
        print("SMS content: \(count) synthetic checks passed; no device or SMS access.")
    }
}
