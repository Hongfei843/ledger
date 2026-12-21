import Foundation

/// 通知文案的隐私脱敏：应用锁开启时，锁屏 / 通知中心不得出现金额、账户名、贷款名、分类名。
/// 纯函数，方便单测锁定「锁开 / 锁关」两种输出。
enum NotificationCopy {
    static func loan(
        name: String,
        totalMinor: Int64,
        principalMinor: Int64,
        interestMinor: Int64,
        locked: Bool
    ) -> (title: String, body: String) {
        if locked {
            return ("还款提醒", "有一笔还款待处理，解锁轻账后查看金额。")
        }
        return (
            "还款提醒：\(name)",
            "本期应还 \(Money.format(totalMinor))，其中本金 \(Money.format(principalMinor))、利息 \(Money.format(interestMinor))"
        )
    }

    static func card(accountName: String, dueText: String, locked: Bool) -> (title: String, body: String) {
        if locked {
            return ("信用卡还款提醒", "有一笔信用卡还款待处理，解锁轻账后查看。")
        }
        return ("信用卡还款：\(accountName)", "最后还款日 \(dueText)，请核对账单金额")
    }

    static func billIssued(accountName: String, locked: Bool) -> (title: String, body: String) {
        if locked {
            return ("账单已出", "有一张信用卡账单已出，解锁轻账后查看。")
        }
        return ("账单已出：\(accountName)", "记得登记本期账单金额，再核对一下 App 算的对不对。")
    }

    static func recurring(plannedTitle: String, plannedBody: String, locked: Bool) -> (title: String, body: String) {
        if locked {
            return ("周期记账提醒", "有一笔周期账待确认，解锁轻账后查看。")
        }
        return (plannedTitle, plannedBody)
    }

    static func budget(plannedTitle: String, plannedBody: String, locked: Bool) -> (title: String, body: String) {
        if locked {
            return ("预算提醒", "有一项预算接近上限，解锁轻账后查看。")
        }
        return (plannedTitle, plannedBody)
    }

    static func claimFollowUp(title: String, locked: Bool) -> (title: String, body: String) {
        if locked {
            return ("报销跟进提醒", "有一张报销单待跟进，解锁轻账后查看。")
        }
        return ("报销跟进：\(title)", "提交已满 3 天，记得问一下到账进度。")
    }
}