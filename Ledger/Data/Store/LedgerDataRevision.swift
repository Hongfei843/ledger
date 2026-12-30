import Foundation
import Observation

/// 全局数据修订号：每次本地保存成功或外部存储变更时 +1。
/// 首页 / 洞察 / 资产 / 资产总览的快照缓存键只读这个 O(1) 修订号与条数，
/// 不再在每次 body 求值时遍历全部模型累加 updatedAt（P2-08）。
@Observable
final class LedgerDataRevision {
    static let shared = LedgerDataRevision()

    private(set) var value: Int = 0

    private init() {}

    func bump() {
        value &+= 1
    }
}
