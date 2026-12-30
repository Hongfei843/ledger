import Foundation

/// 流水列表的统一确定性排序。
///
/// SwiftData `@Query` 对 `occurredAt` 相同的多笔流水返回顺序不稳定；只在比较发生时间会让
/// 首页最近流水、搜索结果等在同一时刻的两笔（如导入流水与手动转账）之间随机抖动。
/// 统一规则：发生时间倒序 → 创建时间倒序 → id 升序兜底。
enum TxnOrdering {
    static func newestFirst(_ txns: [Txn]) -> [Txn] {
        txns.sorted { lhs, rhs in
            if lhs.occurredAt != rhs.occurredAt { return lhs.occurredAt > rhs.occurredAt }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}
