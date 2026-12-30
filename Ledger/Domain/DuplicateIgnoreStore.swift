import Foundation

/// 「这些不是重复」的忽略集合。
///
/// 分组 key 本身用 `|` 拼成（日期|类型|金额|账户|…），所以不能拿 `|` 当集合分隔符：
/// 那样一个 key 会被拆成 6 段，既记不住忽略，计数还会随每次点击一直涨。
/// 这里改用 Unit Separator（\u{1F}），key 里不会出现这个字符。
enum DuplicateIgnoreStore {
    static let separator = "\u{1F}"

    static func keys(from raw: String) -> Set<String> {
        Set(raw.split(separator: Character(separator)).map(String.init).filter { !$0.isEmpty })
    }

    static func raw(from keys: Set<String>) -> String {
        keys.sorted().joined(separator: separator)
    }

    static func adding(_ key: String, to raw: String) -> String {
        var keys = keys(from: raw)
        keys.insert(key)
        return self.raw(from: keys)
    }
}
