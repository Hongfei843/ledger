import Foundation

/// 趋势图下方「一图一结论」纯函数（docs40 判据 7 / docs41 §4.5 / docs43 §3.1）：
/// 不引入新口径，只从已有 buckets 里挑确定性最高月，输出 ≤24 字的中性结论。
enum StatsTrendConclusion {
    struct Bucket {
        let monthStart: Date
        let expenseMinor: Int64
    }

    static func make(
        buckets: [Bucket],
        averageMinor: Int64,
        calendar: Calendar = AppCalendar.gregorian
    ) -> String {
        guard !buckets.isEmpty, averageMinor > 0 else { return "再记几笔就能看出趋势。" }
        // 金额降序 → 月份升序，避免并列时依赖数组顺序。
        guard let peak = buckets.min(by: { lhs, rhs in
            if lhs.expenseMinor != rhs.expenseMinor { return lhs.expenseMinor > rhs.expenseMinor }
            return lhs.monthStart < rhs.monthStart
        }) else { return "再记几笔就能看出趋势。" }
        let month = calendar.component(.month, from: peak.monthStart)
        return "月均 \(Money.format(averageMinor))，最高 \(month) 月"
    }
}
