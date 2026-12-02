import Foundation

/// 最近搜索词：只存在本机 `UserDefaults`，不联网、不上传。
///
/// 规则很简单——最新的排前面、去重、最多 6 条、空白不进表。
/// 抽成独立类型是为了能单测（视图里直接读写 `UserDefaults` 很难验）。
enum SearchHistory {
    static let storageKey = "search.recentKeywords"
    static let limit = 6

    static func load(defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: storageKey) ?? []
    }

    @discardableResult
    static func record(_ keyword: String, defaults: UserDefaults = .standard) -> [String] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return load(defaults: defaults) }

        var items = load(defaults: defaults)
        items.removeAll { $0.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
        items.insert(trimmed, at: 0)
        if items.count > limit {
            items = Array(items.prefix(limit))
        }
        defaults.set(items, forKey: storageKey)
        return items
    }

    static func remove(_ keyword: String, defaults: UserDefaults = .standard) -> [String] {
        var items = load(defaults: defaults)
        items.removeAll { $0.localizedCaseInsensitiveCompare(keyword) == .orderedSame }
        defaults.set(items, forKey: storageKey)
        return items
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: storageKey)
    }
}
