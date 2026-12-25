import Foundation

/// 账户选择器的统一确定性排序。
///
/// `@Query` 不保证返回顺序；多个设置/确认页直接用 `.first` 取默认账户，顺序不稳会导致
/// 默认账户在两次打开之间变化（预览截图也表现为「比对账户」在现金/信用卡之间跳）。
/// 统一按用户排序 `sortOrder` → 名称 → id 兜底。
enum AccountOrdering {
    static func forPicker(_ accounts: [Account]) -> [Account] {
        accounts.sorted { lhs, rhs in
            if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}
