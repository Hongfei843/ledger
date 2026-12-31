import Foundation

/// 统计首幕「一句结论」纯函数（docs41 §5 / docs43 §3.2）：
/// 用已算好的确定性对比数据生成 ≤24 字中性观察句，不评判好坏、不改任何统计口径。
enum StatsHeroConclusion {
    static func make(
        expenseMinor: Int64,
        previousMinor: Int64,
        hasAnyTxn: Bool,
        comparisonLabel: String = "去年同月"
    ) -> String {
        guard hasAnyTxn else { return "先记一笔，看看这个月的节奏。" }
        if previousMinor <= 0 { return "\(comparisonLabel)没有记录。" }
        let diff = expenseMinor - previousMinor
        if diff == 0 { return "与\(comparisonLabel)持平。" }
        return diff > 0
            ? "比\(comparisonLabel)多 \(Money.format(diff))。"
            : "比\(comparisonLabel)少 \(Money.format(-diff))。"
    }
}
