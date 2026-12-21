import Foundation

/// 报销跟进提醒：已提交的报销单可手动设「3 天后提醒我跟进」。
/// 提醒时间存在 UserDefaults（按报销单 id），不改 SwiftData schema，避免为了小功能做迁移。
enum ClaimReminderStore {
    static let key = "ui.claimReminders.v1"
    static let followUpDays = 3

    static func fireDates(defaults: UserDefaults = .standard) -> [String: TimeInterval] {
        guard let raw = defaults.dictionary(forKey: key) else { return [:] }
        var result: [String: TimeInterval] = [:]
        for (id, value) in raw {
            if let number = value as? NSNumber {
                result[id] = number.doubleValue
            } else if let double = value as? Double {
                result[id] = double
            }
        }
        return result
    }

    static func fireDate(for claimId: UUID, defaults: UserDefaults = .standard) -> Date? {
        guard let stamp = fireDates(defaults: defaults)[claimId.uuidString] else { return nil }
        return Date(timeIntervalSince1970: stamp)
    }

    static func isScheduled(_ claimId: UUID, now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        guard let date = fireDate(for: claimId, defaults: defaults) else { return false }
        return date > now
    }

    /// 已设提醒则取消并返回 nil；未设则设到 3 天后 9:00 并返回该时间。
    @discardableResult
    static func toggle(
        claimId: UUID,
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian,
        defaults: UserDefaults = .standard
    ) -> Date? {
        var dict = fireDates(defaults: defaults)
        if let existing = dict[claimId.uuidString], existing > now.timeIntervalSince1970 {
            dict.removeValue(forKey: claimId.uuidString)
            defaults.set(dict, forKey: key)
            return nil
        }
        let fire = ClaimReminderPlanner.defaultFireDate(now: now, calendar: calendar)
        dict[claimId.uuidString] = fire.timeIntervalSince1970
        defaults.set(dict, forKey: key)
        return fire
    }

    static func cancel(claimId: UUID, defaults: UserDefaults = .standard) {
        var dict = fireDates(defaults: defaults)
        guard dict.removeValue(forKey: claimId.uuidString) != nil else { return }
        defaults.set(dict, forKey: key)
    }
}

/// 提醒时间与文案的纯函数规划，便于单测锁定「3 天后 9:00」「过期不发」。
enum ClaimReminderPlanner {
    struct Plan: Equatable {
        let identifier: String
        let title: String
        let body: String
        let fireDate: Date
    }

    static func defaultFireDate(now: Date, calendar: Calendar = AppCalendar.gregorian) -> Date {
        let target = calendar.date(byAdding: .day, value: ClaimReminderStore.followUpDays, to: now) ?? now
        var comps = calendar.dateComponents([.year, .month, .day], from: target)
        comps.hour = 9
        comps.minute = 0
        return calendar.date(from: comps) ?? target
    }

    static func plan(
        claimId: UUID,
        title: String,
        fireDate: Date,
        now: Date = Date(),
        locked: Bool
    ) -> Plan? {
        guard fireDate > now else { return nil }
        let copy = NotificationCopy.claimFollowUp(title: title, locked: locked)
        return Plan(
            identifier: "claim-\(claimId.uuidString)",
            title: copy.title,
            body: copy.body,
            fireDate: fireDate
        )
    }
}