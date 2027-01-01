import Foundation
import SwiftData

/// 分类排序三档模式（docs/49 §10.2 固定顺序为主，兼顾常用前置与手动自定义）。
enum CategorySortMode: String, CaseIterable, Codable, Identifiable {
    /// 固定默认 sortOrder（默认档，养肌肉记忆）。
    case fixed
    /// 常用智能前置：按近 90 天使用频次降序 + sortOrder 兜底，只在打开记一笔面板时取一次快照。
    case smartOnOpen
    /// 自定义顺序：展示与写回都走 sortOrder（用户在分类管理里手动调整 sortOrder）。
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fixed: return "固定顺序"
        case .smartOnOpen: return "常用前置"
        case .custom: return "手动排序"
        }
    }
}

/// 分类排序偏好读写与排序纯算法。
/// 存 UserDefaults key `"entry.categorySortMode"`（外观交互偏好类，不随业务缓存清理重置）。
enum CategorySortPreference {
    static let defaultsKey = "entry.categorySortMode"
    static let smartWindowDays = 90

    static func mode(defaults: UserDefaults = .standard) -> CategorySortMode {
        guard let raw = defaults.string(forKey: defaultsKey) else { return .fixed }
        return CategorySortMode(rawValue: raw) ?? .fixed
    }

    static func setMode(_ mode: CategorySortMode, defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: defaultsKey)
    }

    static var currentMode: CategorySortMode {
        get { mode() }
        set { setMode(newValue) }
    }

    /// 排序纯函数：
    /// - `.fixed` / `.custom`：按 `sortOrder` 升序（同序按名字、id 稳定兜底）；
    /// - `.smartOnOpen`：按 `usageCounts` 频次降序，次数相同按 `sortOrder` 升序。
    static func sortedCategories(
        _ list: [Category],
        mode: CategorySortMode,
        usageCounts: [UUID: Int] = [:]
    ) -> [Category] {
        switch mode {
        case .fixed, .custom:
            return list.sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        case .smartOnOpen:
            return list.sorted { lhs, rhs in
                let lCount = usageCounts[lhs.id] ?? 0
                let rCount = usageCounts[rhs.id] ?? 0
                if lCount != rCount { return lCount > rCount }
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }
    }

    /// 纯函数统计窗口内各分类使用笔数：只算未软删、`occurredAt` 在 `[cutoff, now]` 内的 expense/income 流水。
    static func usageCounts(
        txns: [Txn],
        since cutoff: Date,
        now: Date = Date()
    ) -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for txn in txns {
            guard txn.deletedAt == nil else { continue }
            guard txn.occurredAt >= cutoff && txn.occurredAt <= now else { continue }
            guard txn.type == .expense || txn.type == .income else { continue }
            guard let categoryId = txn.categoryId else { continue }
            counts[categoryId, default: 0] += 1
        }
        return counts
    }

    /// 打开面板时取一次的近 90 天频次快照：从 context 只读 fetch 流水统计；fetch 失败退回 `[:]`（排序回退固定序）。
    static func makeFrequencySnapshot(
        context: ModelContext,
        now: Date = Date(),
        days: Int = smartWindowDays
    ) -> [UUID: Int] {
        guard let cutoff = AppCalendar.gregorian.date(byAdding: .day, value: -days, to: now) else {
            return [:]
        }
        do {
            let txns = try context.fetch(FetchDescriptor<Txn>())
            return usageCounts(txns: txns, since: cutoff, now: now)
        } catch {
            return [:]
        }
    }
}
