import Foundation

/// 「账单日次日上午 9 点提醒登记账单」的日期计算。
///
/// 从 `NotificationService` 里抽出来是为了能单测：通知本身要真机才能验，
/// 但「下一条提醒落在哪一天」是纯算术，错了会让提醒整月不出现。
enum BillIssuedReminderPlanner {
    /// 提醒时刻：出账日次日的 9:00。
    static let fireHour = 9

    /// 下一次提醒时间；`billDay < 1` 表示这张卡没设账单日，返回 nil。
    ///
    /// 规则：取最近一次出账日的次日 9:00；如果这个时间已经过去，就顺延一个月，
    /// 保证返回的一定是「未来」的时间（否则系统会立刻弹或干脆不弹）。
    static func fireDate(
        billDay: Int,
        dueDay: Int,
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian
    ) -> Date? {
        guard billDay >= 1 else { return nil }
        let cycle = CreditCardCycle(billDay: billDay, dueDay: dueDay)
        guard let bill = cycle.latestBillDate(reference: now, calendar: calendar) else { return nil }

        var candidate = calendar.date(byAdding: .day, value: 1, to: bill) ?? bill
        // 最多顺延 14 次：正常只会用到 1–2 次，这个上限只是防御死循环。
        for _ in 0..<14 {
            if let fire = atNine(candidate, calendar: calendar), fire > now {
                return fire
            }
            guard let next = calendar.date(byAdding: .month, value: 1, to: candidate) else { return nil }
            candidate = next
        }
        return nil
    }

    private static func atNine(_ day: Date, calendar: Calendar) -> Date? {
        var comps = calendar.dateComponents([.year, .month, .day], from: day)
        comps.hour = fireHour
        comps.minute = 0
        comps.second = 0
        return calendar.date(from: comps)
    }
}
