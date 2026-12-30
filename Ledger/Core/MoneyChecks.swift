import Foundation

/// 兼容入口：`Money.checked*` 委托给 `MoneyArithmetic` 单一实现（docs39 §2.5）。
/// 不改变 `Money.parse` 的宽容度与 `Money.minor(_:)` 的 Int64.max 饱和语义；
/// 需要「结果不合法就失败」的统计/预算/报销聚合改用这些返回 Optional 的函数。
extension Money {
    static func checkedAdd(_ lhs: Int64, _ rhs: Int64) -> Int64? {
        MoneyArithmetic.checkedAdd(lhs, rhs)
    }

    static func checkedSub(_ lhs: Int64, _ rhs: Int64) -> Int64? {
        MoneyArithmetic.checkedSub(lhs, rhs)
    }

    static func checkedSum<S: Sequence>(_ values: S) -> Int64? where S.Element == Int64 {
        MoneyArithmetic.checkedSum(values)
    }
}
