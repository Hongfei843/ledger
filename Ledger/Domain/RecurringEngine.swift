import Foundation

/// 周期性交易的日期推算（纯逻辑，便于测试）
enum RecurringEngine {
    static func nextDate(
        after date: Date,
        frequency: RecurrenceFrequency,
        interval: Int,
        calendar: Calendar = AppCalendar.gregorian,
        anchor: Date? = nil
    ) -> Date? {
        let step = max(1, interval)
        switch frequency {
        case .daily:
            return calendar.date(byAdding: .day, value: step, to: date)
        case .weekly:
            return calendar.date(byAdding: .weekOfYear, value: step, to: date)
        case .monthly, .yearly:
            let unit: Calendar.Component = frequency == .monthly ? .month : .year
            // 锚定原始「日」逐期推算，避免 1/31 → 2/28 → 3/28 的日期漂移。
            // 未提供 anchor 时退回旧行为（钳位后继续加月），保持对既有调用的兼容。
            guard let anchor else {
                return calendar.date(byAdding: unit, value: step, to: date)
            }
            let anchorComps = calendar.dateComponents([.year, .month, .day], from: anchor)
            let anchorMonth = anchorComps.month ?? 1
            let anchorDay = anchorComps.day ?? 1
            var k = 1
            while k <= 600 {
                var targetComps = DateComponents()
                if frequency == .monthly {
                    targetComps.year = anchorComps.year
                    targetComps.month = anchorMonth + k * step
                } else {
                    targetComps.year = (anchorComps.year ?? 1) + k * step
                    targetComps.month = anchorMonth
                }
                targetComps.day = 1
                guard let firstOfTarget = calendar.date(from: targetComps),
                      let dayRange = calendar.range(of: .day, in: .month, for: firstOfTarget) else {
                    return nil
                }
                let day = min(anchorDay, dayRange.count)
                guard let candidate = calendar.date(bySetting: .day, value: day, of: firstOfTarget),
                      candidate > date else {
                    k += 1
                    continue
                }
                return candidate
            }
            return nil
        }
    }

    /// 算出从 rule.nextDate 到今天（含）之间所有应生成的日期。
    /// 最多返回 limit 条，避免长时间没用 App 后一次性灌入几百笔。
    static func dueDates(
        rule: RecurringRule,
        upTo today: Date,
        limit: Int = 40,
        calendar: Calendar = AppCalendar.gregorian
    ) -> [Date] {
        guard !rule.isPaused, rule.deletedAt == nil else { return [] }
        let end = calendar.startOfDay(for: today)
        var cursor = rule.nextDate
        var result: [Date] = []

        while calendar.startOfDay(for: cursor) <= end, result.count < limit {
            result.append(cursor)
            guard let next = nextDate(
                after: cursor,
                frequency: rule.frequency,
                interval: rule.interval,
                calendar: calendar,
                anchor: rule.startDate
            ) else {
                break
            }
            cursor = next
        }
        return result
    }
}
