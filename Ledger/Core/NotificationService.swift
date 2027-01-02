import Foundation
import SwiftData
import UserNotifications

/// 本地通知：还款提醒、账单提醒、周期记账提醒与对账/备份提醒。
/// 全部本地调度，不联网、不推送。
enum NotificationService {
    static let enabledKey = "ui.reminders.enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledKey)
    }

    /// 应用锁是否开启。通知属于对外可见通道，锁开启时一律使用脱敏文案（不含金额/账户/贷款/分类名）。
    static var isLocked: Bool {
        UserDefaults.standard.bool(forKey: "security.lockEnabled")
    }

    static func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    /// 重排所有提醒：贷款剩余期次 + 信用卡还款日 + 周期记账 + 月度对账/备份。
    /// - Parameter rules: 周期规则（房租、订阅等）；传空数组等于清掉周期提醒。
    static func reschedule(loans: [Loan], items: [LoanScheduleItem], accounts: [Account], rules: [RecurringRule], claims: [Claim] = [], locked: Bool? = nil) {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        guard isEnabled else { return }
        let lockActive = locked ?? isLocked

        // 贷款：接下来 3 期，提前 3 天与当天各提醒一次
        let upcoming = items
            .filter { $0.deletedAt == nil && !$0.isPaid && $0.dueDate > Date() }
            .sorted { $0.dueDate < $1.dueDate }
            .prefix(6)

        for item in upcoming {
            guard let loan = loans.first(where: { $0.id == item.loanId }) else { continue }
            let copy = NotificationCopy.loan(
                name: loan.name,
                totalMinor: item.totalMinor,
                principalMinor: item.principalMinor,
                interestMinor: item.interestMinor,
                locked: lockActive
            )
            schedule(
                title: copy.title,
                body: copy.body,
                date: item.dueDate,
                identifier: "loan-\(item.id.uuidString)",
                daysBefore: [3, 0]
            )
        }

        // 信用卡：还款日前 3 天与当天
        for account in accounts where account.deletedAt == nil && account.type.isCreditLike {
            guard let dueDay = account.dueDay, dueDay > 0 else { continue }
            let due: Date?
            if let billDay = account.billDay, billDay > 0 {
                due = CreditCardCycle(billDay: billDay, dueDay: dueDay).dueDate(reference: Date())
            } else {
                // 只设还款日未设账单日也按每月固定还款日提醒，不再静默漏掉提醒
                due = CreditCardBillService.nextStandaloneDueDate(dueDay: dueDay, reference: Date())
            }
            guard let due else { continue }
            let copy = NotificationCopy.card(
                accountName: account.name,
                dueText: DateFormatter.ledgerShort.string(from: due),
                locked: lockActive
            )
            schedule(
                title: copy.title,
                body: copy.body,
                date: due,
                identifier: "card-\(account.id.uuidString)",
                daysBefore: [3, 0]
            )
        }

        scheduleRecurringReminders(rules: rules, locked: lockActive)
        scheduleClaimReminders(claims: claims, locked: lockActive)
        scheduleMonthlyReconciliation()
        scheduleBillIssuedReminders(accounts: accounts, locked: lockActive)
        scheduleBackupReminder()
    }

    /// 从数据库一次抓齐需要的表再重排；视图里只需要 `reschedule(context:)` 一行。
    static func reschedule(context: ModelContext) {
        let loans = (try? context.fetch(FetchDescriptor<Loan>())) ?? []
        let items = (try? context.fetch(FetchDescriptor<LoanScheduleItem>())) ?? []
        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let rules = (try? context.fetch(FetchDescriptor<RecurringRule>())) ?? []
        let claims = (try? context.fetch(FetchDescriptor<Claim>())) ?? []
        reschedule(loans: loans, items: items, accounts: accounts, rules: rules, claims: claims)
        scheduleBudgetAlerts(context: context, locked: isLocked)
    }

    /// 报销跟进：只给「已提交」且用户手动设了提醒的报销单排一条本地通知；
    /// 已到账 / 已关闭会自动跳过，撤销关闭后重新调度即可恢复。
    private static func scheduleClaimReminders(claims: [Claim], locked: Bool = false) {
        let calendar = AppCalendar.gregorian
        let now = Date()
        for claim in claims where claim.deletedAt == nil && claim.status == .submitted {
            guard let fire = ClaimReminderStore.fireDate(for: claim.id) else { continue }
            guard let plan = ClaimReminderPlanner.plan(
                claimId: claim.id,
                title: claim.title,
                fireDate: fire,
                now: now,
                locked: locked
            ) else { continue }
            let content = UNMutableNotificationContent()
            content.title = plan.title
            content.body = plan.body
            content.sound = .default
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: plan.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: plan.identifier, content: content, trigger: trigger)
            )
        }
    }

    /// 预算提醒：把当月支出与预算比对，80% 与超支各提醒一次。
    /// 预算条数少（个位数），这里直接全量算，不特殊优化。
    private static func scheduleBudgetAlerts(context: ModelContext, locked: Bool = false) {
        let budgets = (try? context.fetch(FetchDescriptor<Budget>())) ?? []
        guard !budgets.isEmpty else { return }
        let txns = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let bookId = BookScope.currentId
        let liveBudgets = budgets.filter {
            $0.deletedAt == nil && (bookId == nil || $0.bookId == bookId)
        }
        guard !liveBudgets.isEmpty else { return }

        let period = BudgetService.monthRange(for: Date(), calendar: AppCalendar.gregorian)
        let rows = BudgetService.progress(
            budgets: liveBudgets,
            txns: txns,
            period: period,
            bookId: bookId
        )
        let names = Dictionary(
            uniqueKeysWithValues: categories.filter { $0.deletedAt == nil }.map { ($0.id, $0.name) }
        )
        let alerts = BudgetAlertPlanner.plan(rows: rows, names: names, now: Date(), calendar: AppCalendar.gregorian)

        let calendar = AppCalendar.gregorian
        for alert in alerts {
            let content = UNMutableNotificationContent()
            let copy = NotificationCopy.budget(plannedTitle: alert.title, plannedBody: alert.body, locked: locked)
            content.title = copy.title
            content.body = copy.body
            content.sound = .default
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: alert.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: alert.identifier, content: content, trigger: trigger)
            )
        }
    }

    /// 周期记账：下次生成日当天 9:00 提醒；提前 3 天的提醒交给 App 打开时自然滚动。
    /// 全部日期计算在 `RecurringReminderPlanner` 里，便于单测。
    private static func scheduleRecurringReminders(rules: [RecurringRule], locked: Bool = false) {
        let calendar = AppCalendar.gregorian
        let now = Date()
        for rule in rules where rule.deletedAt == nil && !rule.isPaused {
            let reminders = RecurringReminderPlanner.plan(
                ruleId: rule.id,
                title: rule.title,
                amountText: Money.format(rule.amountMinor),
                nextDate: rule.nextDate,
                now: now,
                calendar: calendar
            )
            for reminder in reminders {
                let content = UNMutableNotificationContent()
                let copy = NotificationCopy.recurring(plannedTitle: reminder.title, plannedBody: reminder.body, locked: locked)
                content.title = copy.title
                content.body = copy.body
                content.sound = .default

                let comps = calendar.dateComponents(
                    [.year, .month, .day, .hour, .minute],
                    from: reminder.fireDate
                )
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                let request = UNNotificationRequest(
                    identifier: reminder.identifier,
                    content: content,
                    trigger: trigger
                )
                UNUserNotificationCenter.current().add(request)
            }
        }
    }

    /// 账单日次日提醒登记账单
    private static func scheduleBillIssuedReminders(accounts: [Account], locked: Bool = false) {
        let calendar = AppCalendar.gregorian
        for account in accounts where account.deletedAt == nil && account.type.isCreditLike {
            guard let billDay = account.billDay, billDay >= 1 else { continue }
            // 日期算术全在 BillIssuedReminderPlanner 里（可单测）：出账日次日 9:00，过了就顺延一个月。
            guard let fire = BillIssuedReminderPlanner.fireDate(
                billDay: billDay,
                dueDay: account.dueDay ?? 20,
                now: Date(),
                calendar: calendar
            ) else { continue }

            let content = UNMutableNotificationContent()
            let copy = NotificationCopy.billIssued(accountName: account.name, locked: locked)
            content.title = copy.title
            content.body = copy.body
            content.sound = .default

            var comps = calendar.dateComponents([.year, .month, .day], from: fire)
            comps.hour = 9
            comps.minute = 0
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "bill-\(account.id.uuidString)", content: content, trigger: trigger)
            )
        }
    }

    /// 每周日晚提醒导出备份
    private static func scheduleBackupReminder() {
        var comps = DateComponents()
        comps.weekday = 1 // 周日
        comps.hour = 20
        comps.minute = 0

        let content = UNMutableNotificationContent()
        content.title = "该备份了"
        content.body = "数据只在这台手机上，我的 → 备份与恢复，存一份到文件 App。"
        content.sound = .default

        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "backup-weekly", content: content, trigger: trigger)
        )
    }

    /// 每月 1 号 20:00 提醒对账（重复触发）
    private static func scheduleMonthlyReconciliation() {
        var comps = DateComponents()
        comps.day = 1
        comps.hour = 20
        comps.minute = 0

        let content = UNMutableNotificationContent()
        content.title = "该对账了"
        content.body = "花两分钟核对各账户余额，账才不会越记越偏。"
        content.sound = .default

        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
        let request = UNNotificationRequest(identifier: "reconcile-monthly", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }

    private static func schedule(
        title: String,
        body: String,
        date: Date,
        identifier: String,
        daysBefore: [Int]
    ) {
        let calendar = AppCalendar.gregorian
        for offset in daysBefore {
            guard let fireDate = calendar.date(byAdding: .day, value: -offset, to: date) else { continue }
            var comps = calendar.dateComponents([.year, .month, .day], from: fireDate)
            comps.hour = 9
            comps.minute = 0
            guard let fire = calendar.date(from: comps), fire > Date() else { continue }

            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default

            let trigger = UNCalendarNotificationTrigger(
                dateMatching: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire),
                repeats: false
            )
            let request = UNNotificationRequest(
                identifier: "\(identifier)-\(offset)",
                content: content,
                trigger: trigger
            )
            UNUserNotificationCenter.current().add(request)
        }
    }
}
