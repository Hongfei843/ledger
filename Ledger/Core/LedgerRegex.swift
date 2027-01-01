import Foundation

/// 线程安全的 NSRegularExpression 缓存与范围匹配工具。
/// 背景：实测在 macOS 26 / 新版 Darwin Foundation 上，`String.range(of:options: .regularExpression)`
/// 对**不匹配**的锚定正则会错误返回全串范围而非 nil（而 `NSRegularExpression` 行为正确）。
/// 因此新代码统一走本助手，返回与 `String.range` 相同的 `Range<String.Index>?`，调用处零心智负担。
enum LedgerRegex {
    private static let lock = NSLock()
    private static var cache: [String: NSRegularExpression] = [:]

    static func regex(for pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        let key = "\(options.rawValue)|\(pattern)"
        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        guard let compiled = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        lock.lock()
        cache[key] = compiled
        lock.unlock()
        return compiled
    }

    static func firstRange(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> Range<String.Index>? {
        guard let regex = regex(for: pattern, options: options) else { return nil }
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        guard let match = regex.firstMatch(in: text, options: [], range: fullRange),
              match.range.location != NSNotFound else { return nil }
        return Range(match.range, in: text)
    }

    static func contains(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> Bool {
        firstRange(pattern, in: text, options: options) != nil
    }
}
