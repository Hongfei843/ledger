import Foundation

/// 金额聚合的显式溢出语义（docs39 §2.5 / docs43 §4.2）。
/// 不改变 `Money.parse` 的宽容度，也不改变 `Money.minor(_:)` 的 Int64.max 饱和语义；
/// 统计 / 预算 / 报销聚合可按需选 checked（报出溢出）或 saturating（显式饱和）。
enum MoneyArithmetic {
    /// 精确加；溢出返回 nil，由调用方决定拒绝导入还是提示。
    static func checkedAdd(_ lhs: Int64, _ rhs: Int64) -> Int64? {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : value
    }

    /// 精确减；溢出返回 nil。
    static func checkedSub(_ lhs: Int64, _ rhs: Int64) -> Int64? {
        let (value, overflow) = lhs.subtractingReportingOverflow(rhs)
        return overflow ? nil : value
    }

    /// 精确求和；任一中间步骤溢出即返回 nil。
    static func checkedSum<S: Sequence>(_ values: S) -> Int64? where S.Element == Int64 {
        var total: Int64 = 0
        for value in values {
            guard let next = checkedAdd(total, value) else { return nil }
            total = next
        }
        return total
    }

    /// 饱和加：正数溢出钳到 Int64.max，负数溢出钳到 Int64.min（与 Money.minor 一致）。
    static func saturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        guard overflow else { return value }
        return rhs > 0 ? Int64.max : Int64.min
    }

    /// 饱和减：向下溢出钳到 Int64.min，向上溢出钳到 Int64.max。
    static func saturatingSub(_ lhs: Int64, _ rhs: Int64) -> Int64 {
        let (value, overflow) = lhs.subtractingReportingOverflow(rhs)
        guard overflow else { return value }
        return rhs > 0 ? Int64.min : Int64.max
    }

    /// 饱和求和；同时返回是否发生过溢出，供审计/报告使用。
    static func saturatingSum<S: Sequence>(_ values: S) -> (total: Int64, didOverflow: Bool) where S.Element == Int64 {
        var total: Int64 = 0
        var didOverflow = false
        for value in values {
            let (next, overflow) = total.addingReportingOverflow(value)
            if overflow {
                didOverflow = true
                total = value > 0 ? Int64.max : Int64.min
            } else {
                total = next
            }
        }
        return (total, didOverflow)
    }
}
