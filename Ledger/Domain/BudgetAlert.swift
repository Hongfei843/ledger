import Foundation

struct BudgetAlert: Equatable {
    let identifier: String
    let title: String
    let body: String
    let fireDate: Date
}

/// 预算提醒：只在「用掉 80%」和「已经超了」两个节点各提醒一次，放在当天 20:00。
/// 纯函数，方便断言；真正排程由 `NotificationService` 负责。
enum BudgetAlertPlanner {
    static let warnThreshold = 0.8
    static let reminderHour = 20

    static func plan(
        rows: [BudgetProgress],
        names: [UUID: String],
        totalName: String = "全部支出",
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian
    ) -> [BudgetAlert] {
        let fireDate = nextReminderDate(after: now, calendar: calendar)
        let dayKey = dayKey(for: fireDate, calendar: calendar)

        return rows
            .filter { $0.usedRatio >= warnThreshold }
            .sorted { $0.usedRatio > $1.usedRatio }
            .map { row in
                let name = row.categoryId.flatMap { names[$0] } ?? totalName
                let spent = Money.format(row.spentMinor)
                let limit = Money.format(row.limitMinor)
                let percent = Int((row.usedRatio * 100).rounded())
                let title: String
                let body: String
                if row.isOverBudget {
                    title = "「\(name)」本月预算已用完"
                    body = "已花 \(spent)，预算 \(limit)。接下来再花就会超。"
                } else {
                    title = "「\(name)」预算用到 \(percent)%"
                    body = "已花 \(spent)，预算 \(limit)，还剩 \(Money.format(row.remainingMinor))。"
                }
                return BudgetAlert(
                    identifier: "budget-\(row.budgetId.uuidString)-\(dayKey)",
                    title: title,
                    body: body,
                    fireDate: fireDate
                )
            }
    }

    /// 今天还没到 20:00 就今天提醒，否则明天。
    static func nextReminderDate(after now: Date, calendar: Calendar) -> Date {
        var components = calendar.dateComponents([.year, .month, .day], from: now)
        components.hour = reminderHour
        components.minute = 0
        components.second = 0
        let today = calendar.date(from: components) ?? now
        if today > now { return today }
        return calendar.date(byAdding: .day, value: 1, to: today) ?? today
    }

    private static func dayKey(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
