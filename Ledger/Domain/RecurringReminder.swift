import Foundation

/// 周期记账的提醒计划（纯函数，便于单测）。
///
/// 触发点：`nextDate` 当天 09:00 一次；`nextDate - 3 天` 09:00 再提前一次（跨月由 Calendar 处理）。
/// 已经过去的时间点直接丢弃，避免排进通知中心后立刻弹一堆旧提醒。
struct RecurringReminder: Equatable {
    let identifier: String
    let title: String
    let body: String
    let fireDate: Date
}

enum RecurringReminderPlanner {
    /// 提前提醒的天数；`0` 表示当天。
    static let leadDays = [3, 0]

    static func plan(
        ruleId: UUID,
        title: String,
        amountText: String,
        nextDate: Date,
        now: Date,
        calendar: Calendar = AppCalendar.gregorian,
        leadDays: [Int] = RecurringReminderPlanner.leadDays
    ) -> [RecurringReminder] {
        var reminders: [RecurringReminder] = []
        for offset in leadDays {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: nextDate) else { continue }
            guard let fire = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) else { continue }
            guard fire > now else { continue }

            let identifier = offset == 0
                ? "recur-\(ruleId.uuidString)-today"
                : "recur-\(ruleId.uuidString)-d\(offset)"
            let reminderTitle = offset == 0
                ? "今天该记：\(title)"
                : "还有 \(offset) 天：\(title)"
            reminders.append(
                RecurringReminder(
                    identifier: identifier,
                    title: reminderTitle,
                    body: "\(amountText)。记完顺手核一下账户余额。",
                    fireDate: fire
                )
            )
        }
        return reminders.sorted { $0.fireDate < $1.fireDate }
    }
}
