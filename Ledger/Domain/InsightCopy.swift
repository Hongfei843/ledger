import Foundation

/// 洞察与环比文案的「温和、不评判、去惊吓」纯函数（DEF-27 与拍板定调第 3 条）。
/// 原则：基数小造成的大涨幅只说差额、不说几千 %；储蓄率负零 `-0%` 归一为 `0%`；环比中性不红绿。
enum InsightCopy {
    /// 四舍五入到整数百分点，并把 `-0` 钳为 `0`（Double(-0.2).rounded() 是 -0.0，转 Int 才是 0，但格式化字符串易出 -0%）。
    static func wholePercent(_ ratio: Double) -> Int {
        guard ratio.isFinite else { return 0 }
        let rounded = (ratio * 100).rounded()
        if rounded == 0 { return 0 }
        if rounded >= Double(Int.max) { return Int.max }
        if rounded <= Double(Int.min) { return Int.min }
        return Int(rounded)
    }

    static func percentText(_ ratio: Double) -> String {
        "\(wholePercent(ratio))%"
    }

    static func signedPercentText(_ ratio: Double) -> String {
        let value = wholePercent(ratio)
        if value == 0 { return "0%" }
        return value > 0 ? "+\(value)%" : "\(value)%"
    }

    /// 同比/环比变化文案：涨幅超过 +150% 或跌幅超过 -50%（基数小导致比例失真/刺眼）时改说差额，不再甩 `+4280%` / `-99%`。
    static func comparisonChangeText(current: Int64, previous: Int64) -> String {
        guard previous > 0 else { return "—" }
        let diff = current - previous
        if diff == 0 { return "持平" }
        let ratio = Double(diff) / Double(previous)
        if ratio > 1.5 || ratio < -0.5 {
            return diff > 0
                ? "多 \(Money.format(diff))"
                : "少 \(Money.format(-diff))"
        }
        return signedPercentText(ratio)
    }

    /// 「比上月多/少 …」自然语句片段：大跳变说差额、小变化说百分点、0 或负零说持平，绝不出现 10444% 或 -0%。
    static func monthChangePhrase(current: Int64, previous: Int64) -> String {
        guard previous > 0 else { return "上月没有对比记录" }
        let diff = current - previous
        if diff == 0 { return "与上月持平" }
        let ratio = Double(diff) / Double(previous)
        if ratio > 1.5 || ratio < -0.5 {
            return diff > 0
                ? "比上月多 \(Money.format(diff))"
                : "比上月少 \(Money.format(-diff))"
        }
        let p = wholePercent(ratio)
        if p == 0 { return "与上月基本持平" }
        return p > 0 ? "比上月多 \(p)%" : "比上月少 \(abs(p))%"
    }

    // MARK: - InsightEngine 文案

    static func jumpTitle(categoryName: String, deltaMinor: Int64) -> String {
        "\(categoryName)比上月多花 \(Money.format(deltaMinor))"
    }

    static func jumpDetail(deltaMinor: Int64) -> String {
        // 标题已陈述具体多花差额（见 `jumpTitle`），detail 只给下一步动作，避免「多花 ¥X：比上月多 ¥X」重复啰嗦。
        _ = deltaMinor
        return "点下方分类排行可以看明细"
    }

    static func outlierTitle(categoryName: String) -> String {
        "有一笔\(categoryName)金额较高"
    }

    static func outlierDetail(amountMinor: Int64, averageMinor: Int64) -> String {
        "这一笔 \(Money.format(amountMinor))，近 90 天同类单笔均值 \(Money.format(averageMinor))"
    }

    static func subscriptionTitle(note: String) -> String {
        "可能是固定订阅：\(note)"
    }

    static func overdueClaimTitle(count: Int) -> String {
        "有 \(count) 笔垫付还未提交报销"
    }

    static func overdueClaimDetail(count: Int, totalMinor: Int64) -> String {
        "合计 \(Money.format(totalMinor))，方便时记得提交"
    }

    struct SavingNote {
        let id: String
        let title: String
        let detail: String
        let positive: Bool
    }

    static func savingNote(incomeMinor: Int64, expenseMinor: Int64) -> SavingNote? {
        guard incomeMinor > 0 else { return nil }
        let balance = incomeMinor - expenseMinor
        let rate = Double(balance) / Double(incomeMinor)
        if rate < 0.1 {
            if balance < 0 {
                return SavingNote(
                    id: "saving-rate-low",
                    title: "本月支出略超收入",
                    detail: "超出的差额为 \(Money.format(-balance))，储蓄率 \(percentText(rate))",
                    positive: false
                )
            }
            if balance == 0 {
                return SavingNote(
                    id: "saving-rate-low",
                    title: "本月收支刚好持平",
                    detail: "收入与支出都是 \(Money.format(incomeMinor))，储蓄率 0%",
                    positive: false
                )
            }
            return SavingNote(
                id: "saving-rate-low",
                title: "本月留下了一点结余",
                detail: "结余 \(Money.format(balance))（储蓄率 \(percentText(rate))），按自己的节奏来",
                positive: false
            )
        }
        if rate > 0.3 {
            return SavingNote(
                id: "saving-rate-good",
                title: "本月储蓄率 \(percentText(rate))",
                detail: "结余 \(Money.format(balance))，继续保持自己的节奏",
                positive: true
            )
        }
        return nil
    }
}
