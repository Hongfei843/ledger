import Foundation

/// 洞察页时间范围快切：月 / 年 / 自定义（拍板 D9-c：复用 `StatsEngine` 任意 `DateInterval` 能力，不改统计公式）。
enum InsightTimeScope: String, CaseIterable, Identifiable {
    case month
    case year
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .month: return "月"
        case .year: return "年"
        case .custom: return "自定义"
        }
    }

    var summaryLabel: String {
        switch self {
        case .month: return "本月"
        case .year: return "本年"
        case .custom: return "本区间"
        }
    }
}

struct InsightTimeSelection: Equatable {
    var scope: InsightTimeScope
    var anchor: Date
    var customStart: Date
    var customEnd: Date

    init(scope: InsightTimeScope = .month, anchor: Date = Date(), customStart: Date? = nil, customEnd: Date? = nil) {
        self.scope = scope
        self.anchor = anchor
        self.customStart = customStart ?? anchor
        self.customEnd = customEnd ?? anchor
    }

    func interval(calendar: Calendar = AppCalendar.gregorian) -> DateInterval {
        switch scope {
        case .month:
            return AppCalendar.monthInterval(containing: anchor)
        case .year:
            let year = calendar.component(.year, from: anchor)
            return StatsEngine.yearInterval(year, calendar: calendar)
        case .custom:
            let low = min(customStart, customEnd)
            let high = max(customStart, customEnd)
            let start = calendar.startOfDay(for: low)
            let endDay = calendar.startOfDay(for: high)
            let end = calendar.date(byAdding: .day, value: 1, to: endDay) ?? endDay.addingTimeInterval(86_400)
            return DateInterval(start: start, end: end)
        }
    }

    func comparisonInterval(calendar: Calendar = AppCalendar.gregorian) -> DateInterval {
        let range = interval(calendar: calendar)
        switch scope {
        case .month:
            return StatsEngine.previousYearInterval(containing: anchor, calendar: calendar)
        case .year:
            let year = calendar.component(.year, from: anchor)
            return StatsEngine.yearInterval(year - 1, calendar: calendar)
        case .custom:
            let length = range.end.timeIntervalSince(range.start)
            return DateInterval(start: range.start.addingTimeInterval(-length), end: range.start)
        }
    }

    var comparisonLabel: String {
        switch scope {
        case .month: return "去年同月"
        case .year: return "去年"
        case .custom: return "上一区间"
        }
    }

    var comparisonShortLabel: String {
        switch scope {
        case .month: return "同比去年同月"
        case .year: return "同比去年"
        case .custom: return "对比上一区间"
        }
    }

    func shifted(by delta: Int, calendar: Calendar = AppCalendar.gregorian) -> InsightTimeSelection {
        var next = self
        switch scope {
        case .month:
            next.anchor = calendar.date(byAdding: .month, value: delta, to: anchor) ?? anchor
        case .year:
            next.anchor = calendar.date(byAdding: .year, value: delta, to: anchor) ?? anchor
        case .custom:
            let rawSpan = calendar.dateComponents([.day], from: calendar.startOfDay(for: customStart), to: calendar.startOfDay(for: customEnd)).day ?? 0
            let days = max(1, abs(rawSpan) + 1)
            let step = delta * days
            next.customStart = calendar.date(byAdding: .day, value: step, to: customStart) ?? customStart
            next.customEnd = calendar.date(byAdding: .day, value: step, to: customEnd) ?? customEnd
            next.anchor = next.customStart
        }
        return next
    }

    /// 月份与年份不允许切到未来；自定义区间由用户明确选日期，允许自由移动。
    func canShiftForward(now: Date = Date(), calendar: Calendar = AppCalendar.gregorian) -> Bool {
        switch scope {
        case .month:
            let thisMonth = AppCalendar.monthInterval(containing: now).start
            return interval(calendar: calendar).start < thisMonth
        case .year:
            let thisYear = StatsEngine.yearInterval(calendar.component(.year, from: now), calendar: calendar).start
            return interval(calendar: calendar).start < thisYear
        case .custom:
            return true
        }
    }

    func title(calendar: Calendar = AppCalendar.gregorian) -> String {
        switch scope {
        case .month:
            let c = calendar.dateComponents([.year, .month], from: anchor)
            return "\(c.year ?? 0)年\(c.month ?? 1)月"
        case .year:
            let c = calendar.dateComponents([.year], from: anchor)
            return "\(c.year ?? 0)年"
        case .custom:
            let range = interval(calendar: calendar)
            let lastDay = calendar.date(byAdding: .day, value: -1, to: range.end) ?? range.start
            return "\(Self.shortDate.string(from: range.start)) – \(Self.shortDate.string(from: lastDay))"
        }
    }

    private static let shortDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.calendar = AppCalendar.gregorian
        f.dateFormat = "M/d"
        return f
    }()
}

/// 三口径展示收敛（底层 `StatsEngine` 三口径与垫付逻辑一行不改）：
/// 默认突出「个人消费」；「垫付」只在有垫付数据时给入口。
enum StatsCaliberVisibility {
    static func hasAdvanceData(txns: [Txn], claims: [Claim]) -> Bool {
        if claims.contains(where: { $0.deletedAt == nil }) { return true }
        return txns.contains { $0.deletedAt == nil && $0.type == .expense && $0.isReimbursable }
    }

    static func visibleCaliberOrder(hasAdvanceData: Bool) -> [StatsCaliber] {
        hasAdvanceData ? [.personal, .cashFlow, .advance] : [.personal, .cashFlow]
    }

    static func resolvedCaliber(_ current: StatsCaliber, hasAdvanceData: Bool) -> StatsCaliber {
        if current == .advance && !hasAdvanceData { return .personal }
        return current
    }
}

/// 趋势图分桶（柱图与年/自定义粒度适配），全部通过 `StatsEngine` 同一出口取数。
enum InsightTrendMath {
    static func isDailyGranularity(scope: InsightTimeScope, interval: DateInterval) -> Bool {
        guard scope == .custom else { return false }
        return interval.end.timeIntervalSince(interval.start) <= 62 * 86_400
    }

    static func buckets(
        scope: InsightTimeScope,
        interval: DateInterval,
        anchor: Date,
        txns: [Txn],
        claims: [Claim],
        caliber: StatsCaliber,
        trendMonths: Int,
        calendar: Calendar = AppCalendar.gregorian
    ) -> [MonthBucket] {
        switch scope {
        case .month:
            return StatsEngine.byMonth(
                months: max(1, trendMonths),
                endingAt: interval.start,
                txns: txns,
                claims: claims,
                caliber: caliber
            )
        case .year:
            // 取所选年份的 1…12 月（byMonth 以 endingAt 所在月为最后一桶向前数 12 个月）。
            let year = calendar.component(.year, from: anchor)
            guard let decStart = calendar.date(from: DateComponents(year: year, month: 12, day: 1)) else { return [] }
            return StatsEngine.byMonth(
                months: 12,
                endingAt: decStart,
                txns: txns,
                claims: claims,
                caliber: caliber
            )
        case .custom:
            if isDailyGranularity(scope: scope, interval: interval) {
                let days = daysInInterval(interval, calendar: calendar, limit: 62)
                return days.map { day in
                    let end = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
                    let s = StatsEngine.summary(range: DateInterval(start: day, end: end), caliber: caliber, txns: txns, claims: claims)
                    return MonthBucket(
                        id: Self.dayKeyFormatter.string(from: day),
                        monthStart: day,
                        incomeMinor: s.incomeMinor,
                        expenseMinor: s.expenseMinor
                    )
                }
            } else {
                // 自定义跨年/长区间：按月分桶，首尾月截断到实际自定义边界，桶数上限 24 防柱子过密。
                var result: [MonthBucket] = []
                let comps = calendar.dateComponents([.year, .month], from: interval.start)
                var cursor = calendar.date(from: comps) ?? interval.start
                while cursor < interval.end && result.count < 24 {
                    let nextMonth = calendar.date(byAdding: .month, value: 1, to: cursor) ?? cursor.addingTimeInterval(30 * 86_400)
                    let subStart = max(cursor, interval.start)
                    let subEnd = min(nextMonth, interval.end)
                    if subEnd > subStart {
                        let s = StatsEngine.summary(range: DateInterval(start: subStart, end: subEnd), caliber: caliber, txns: txns, claims: claims)
                        result.append(MonthBucket(
                            id: AppCalendar.monthKey(cursor),
                            monthStart: cursor,
                            incomeMinor: s.incomeMinor,
                            expenseMinor: s.expenseMinor
                        ))
                    }
                    cursor = nextMonth
                }
                return result
            }
        }
    }

    private static func daysInInterval(_ interval: DateInterval, calendar: Calendar, limit: Int) -> [Date] {
        var result: [Date] = []
        var cursor = calendar.startOfDay(for: interval.start)
        while cursor < interval.end && result.count < limit {
            result.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return result
    }

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

/// 日历热力数据：按周一对齐（跟随 `AppCalendar.gregorian.firstWeekday = 2`）的 7 列纯色阶网格。
/// 支出净额口径完全复用 `StatsEngine.includesExpense / includesRefund`（退款冲减当天原支出，与排行一致）。
enum CalendarHeatmapMath {
    struct Cell: Equatable, Identifiable {
        let slot: Int
        let day: Date?
        let expenseMinor: Int64
        let count: Int
        let isToday: Bool

        var id: String { "heat-slot-\(slot)" }
    }

    static func cells(
        monthAnchor: Date,
        txns: [Txn],
        claims: [Claim],
        caliber: StatsCaliber,
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian
    ) -> [Cell] {
        let comps = calendar.dateComponents([.year, .month], from: monthAnchor)
        guard let monthStart = calendar.date(from: comps),
              let nextMonth = calendar.date(byAdding: .month, value: 1, to: monthStart) else { return [] }
        let monthRange = DateInterval(start: monthStart, end: nextMonth)
        let openClaims = StatsEngine.openClaimIds(claims: claims)
        let claimsById = Dictionary(claims.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let txnsById = StatsEngine.indexById(txns)

        var grossByDay: [Date: Int64] = [:]
        var refundByDay: [Date: Int64] = [:]
        var countByDay: [Date: Int] = [:]
        for txn in txns where txn.deletedAt == nil && monthRange.contains(txn.occurredAt) {
            let day = calendar.startOfDay(for: txn.occurredAt)
            if StatsEngine.includesExpense(txn, caliber: caliber, openClaims: openClaims, claimsById: claimsById) {
                grossByDay[day, default: 0] += txn.amountMinor
                countByDay[day, default: 0] += 1
            } else if StatsEngine.includesRefund(txn, caliber: caliber, txnsById: txnsById, openClaims: openClaims, claimsById: claimsById) {
                refundByDay[day, default: 0] += txn.amountMinor
            }
        }

        let weekday = calendar.component(.weekday, from: monthStart)
        let firstWeekday = calendar.firstWeekday
        let leadingPads = (weekday - firstWeekday + 7) % 7

        var result: [Cell] = (0..<leadingPads).map { slot in Cell(slot: slot, day: nil, expenseMinor: 0, count: 0, isToday: false) }
        var cursor = monthStart
        while cursor < nextMonth {
            let net = RefundService.netExpense(expenseMinor: grossByDay[cursor] ?? 0, refundMinor: refundByDay[cursor] ?? 0)
            result.append(Cell(
                slot: result.count,
                day: cursor,
                expenseMinor: max(0, net),
                count: countByDay[cursor] ?? 0,
                isToday: calendar.isDate(cursor, inSameDayAs: now)
            ))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        while result.count % 7 != 0 {
            let slot = result.count
            result.append(Cell(slot: slot, day: nil, expenseMinor: 0, count: 0, isToday: false))
        }
        return result
    }

    /// 热力档位：0 = 无开销；1…4 按当月最大单日支出分四档（单色阶填充，不用渐变）。
    static func level(expenseMinor: Int64, maxExpenseMinor: Int64) -> Int {
        guard expenseMinor > 0, maxExpenseMinor > 0 else { return 0 }
        let ratio = Double(expenseMinor) / Double(maxExpenseMinor)
        let raw = Int(ceil(ratio * Double(levelCountMax)))
        return min(levelCountMax, max(1, raw))
    }

    /// 分布排名热力档位（用于 UI 日历热力）：按当月「非零支出日」的百分位排名分 4 档。
    /// 避免单笔房租/大额把其它几十到几百元的日常消费全压进同一最浅档；同金额并列取平均名次保证同色。
    static func quantileLevel(expenseMinor: Int64, sortedNonZeroExpenses: [Int64]) -> Int {
        guard expenseMinor > 0, !sortedNonZeroExpenses.isEmpty else { return 0 }
        let count = sortedNonZeroExpenses.count
        if count == 1 { return 3 }
        if count == 2 { return expenseMinor >= sortedNonZeroExpenses[1] ? 4 : 2 }
        var lessCount = 0
        var equalCount = 0
        for v in sortedNonZeroExpenses {
            if v < expenseMinor { lessCount += 1 } else if v == expenseMinor { equalCount += 1 }
        }
        let rank = (Double(lessCount) + 0.5 * Double(equalCount)) / Double(count)
        if rank <= 0.25 { return 1 }
        if rank <= 0.55 { return 2 }
        if rank <= 0.85 { return 3 }
        return 4
    }

    private static let levelCountMax = CalendarHeatScale.levelCount
}
