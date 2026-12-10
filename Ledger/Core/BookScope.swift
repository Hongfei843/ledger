import Foundation

/// 当前账本。用一个 UserDefaults key 存当前 bookId，各页面按它做数据过滤。
enum BookScope {
    static let key = "book.currentId"

    static var currentId: UUID? {
        guard let raw = UserDefaults.standard.string(forKey: key) else { return nil }
        return UUID(uuidString: raw)
    }

    static func setCurrent(_ id: UUID?) {
        if let id {
            UserDefaults.standard.set(id.uuidString, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// 页面里统一用这个判断。
    ///
    /// 1.1 起改掉「没设当前账本就看全部」的老口径：那样在首次启动或切账本的瞬间，
    /// 会把两个账本的流水混在一屏里（审查报告 §3 P0）。现在的规则是
    /// 「以传进来的 raw 为准，raw 无效时回落到 currentId，两者都没有就什么都不匹配」，
    /// 并由 SeedData 在启动时保证一定有一个当前账本，所以正常流程不会空白。
    static func matches(_ bookId: UUID, raw: String) -> Bool {
        guard let current = resolvedId(raw: raw) else { return false }
        return current == bookId
    }

    private static func resolvedId(raw: String) -> UUID? {
        if let id = UUID(uuidString: raw) { return id }
        return currentId
    }
}
