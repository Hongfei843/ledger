import XCTest
@testable import Ledger

/// 洞察去惊号文文案、月/年/自定义时间范围、三口径展示收敛、趋势分桶与日历热力纯函数单测。
final class InsightRangeAndCopyTests: XCTestCase {
    private let calendar = AppCalendar.gregorian
    private let bookId = UUID()
    private let accountId = UUID()

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)) ?? Date()
    }

    // MARK: - 文案去惊吓

    func testNegativeZeroPercentIsNormalized() {
        XCTAssertEqual(InsightCopy.wholePercent(-0.0019), 0)
        XCTAssertEqual(InsightCopy.percentText(-0.0019), "0%")
        XCTAssertEqual(InsightCopy.signedPercentText(-0.0019), "0%")
        XCTAssertEqual(InsightCopy.percentText(-0.123), "-12%")
        XCTAssertEqual(InsightCopy.signedPercentText(0.123), "+12%")
    }

    func testHugePercentageChangesSayDifferenceInsteadOfThousandsPercent() {
        let text = InsightCopy.comparisonChangeText(current: 250_000, previous: 5_000)
        XCTAssertFalse(text.contains("%"), "50 倍基数跳变不应展示百分比")
        XCTAssertTrue(text.contains("多"), "改说多花差额：\(text)")

        let drop = InsightCopy.comparisonChangeText(current: 1_000, previous: 100_000)
        XCTAssertFalse(drop.contains("%"))
        XCTAssertTrue(drop.contains("少"))

        XCTAssertEqual(InsightCopy.comparisonChangeText(current: 120_000, previous: 100_000), "+20%")
        XCTAssertEqual(InsightCopy.comparisonChangeText(current: 90_000, previous: 100_000), "-10%")
        XCTAssertEqual(InsightCopy.comparisonChangeText(current: 100_000, previous: 100_000), "持平")
        XCTAssertEqual(InsightCopy.comparisonChangeText(current: 10_000, previous: 0), "—")
    }

    func testSavingNoteEliminatesNegativeZeroAndJudgmentalCopy() {
        // 收入 100 元、支出 100.05 元 → 储蓄率 -0.05%，旧实现 `%.0f%%` 输出「-0%」
        let tinyLoss = InsightCopy.savingNote(incomeMinor: 10_000, expenseMinor: 10_005)
        XCTAssertNotNil(tinyLoss)
        XCTAssertFalse(tinyLoss!.detail.contains("-0%"), "不得出现 -0%：\(tinyLoss!.detail)")
        XCTAssertTrue(tinyLoss!.detail.contains("差额"), "超支说差额：\(tinyLoss!.detail)")
        XCTAssertFalse(tinyLoss!.title.contains("几乎没存下钱"))
        XCTAssertFalse(tinyLoss!.positive)

        let exactFlat = InsightCopy.savingNote(incomeMinor: 50_000, expenseMinor: 50_000)
        XCTAssertEqual(exactFlat?.title, "本月收支刚好持平")
        XCTAssertTrue(exactFlat!.detail.contains("0%"))

        let good = InsightCopy.savingNote(incomeMinor: 100_000, expenseMinor: 50_000)
        XCTAssertEqual(good?.id, "saving-rate-good")
        XCTAssertEqual(good?.title, "本月储蓄率 50%")
        XCTAssertTrue(good!.positive)

        // 介于 10%…30% 之间不硬出储蓄率提醒（沿用原阈值）
        XCTAssertNil(InsightCopy.savingNote(incomeMinor: 100_000, expenseMinor: 80_000))
    }

    func testInsightEngineJumpUsesDifferenceNotPercent() {
        let food = Category(bookId: bookId, name: "餐饮", kind: .expense)
        let anchor = date(2026, 5, 15)
        let smallBase = Txn(bookId: bookId, type: .expense, amountMinor: 100, accountId: accountId, occurredAt: date(2026, 4, 10), categoryId: food.id)
        let current = Txn(bookId: bookId, type: .expense, amountMinor: 50_000, accountId: accountId, occurredAt: date(2026, 5, 10), categoryId: food.id)
        let insights = InsightEngine.generate(monthAnchor: anchor, txns: [smallBase, current], categories: [food], claims: [])
        guard let jump = insights.first(where: { $0.id.hasPrefix("jump-") }) else {
            return XCTFail("应产生分类环比洞察")
        }
        XCTAssertFalse(jump.title.contains("%"), "涨幅标题不应出现百分比：\(jump.title)")
        XCTAssertTrue(jump.title.contains("多花 \(Money.format(50_000 - 100))"), jump.title)
        XCTAssertEqual(jump.level, .info)
        XCTAssertFalse(jump.detail.contains("%"))
    }

    func testInsightEngineSavingDoesNotEmitNegativeZero() {
        let anchor = date(2026, 5, 15)
        let income = Txn(bookId: bookId, type: .income, amountMinor: 10_000, accountId: accountId, occurredAt: date(2026, 5, 5))
        let expense = Txn(bookId: bookId, type: .expense, amountMinor: 10_002, accountId: accountId, occurredAt: date(2026, 5, 6))
        let insights = InsightEngine.generate(monthAnchor: anchor, txns: [income, expense], categories: [], claims: [])
        guard let note = insights.first(where: { $0.id.hasPrefix("saving-rate") }) else {
            return XCTFail("应产生储蓄率洞察")
        }
        XCTAssertFalse(note.detail.contains("-0%"))
    }

    func testMonthChangePhraseUsesDifferenceOrNaturalWordsWithoutShockingPercent() {
        XCTAssertEqual(InsightCopy.monthChangePhrase(current: 120_000, previous: 100_000), "比上月多 20%")
        XCTAssertEqual(InsightCopy.monthChangePhrase(current: 90_000, previous: 100_000), "比上月少 10%")
        XCTAssertEqual(InsightCopy.monthChangePhrase(current: 100_000, previous: 100_000), "与上月持平")
        XCTAssertEqual(InsightCopy.monthChangePhrase(current: 100_100, previous: 100_000), "与上月基本持平")
        let big = InsightCopy.monthChangePhrase(current: 5_272_000, previous: 50_000)
        XCTAssertTrue(big.hasPrefix("比上月多 ¥"), big)
        XCTAssertFalse(big.contains("%"))
        let drop = InsightCopy.monthChangePhrase(current: 1_000, previous: 100_000)
        XCTAssertTrue(drop.hasPrefix("比上月少 ¥"), drop)
        XCTAssertFalse(drop.contains("%"))
        XCTAssertFalse(InsightCopy.monthChangePhrase(current: 100_002, previous: 100_000).contains("-0%"))
    }

    func testMonthChangePhraseWhenNoBase() {
        XCTAssertEqual(InsightCopy.monthChangePhrase(current: 10_000, previous: 0), "上月没有对比记录")
    }

    // MARK: - 时间范围快切

    func testMonthAndYearIntervalsAndComparison() {
        let monthSel = InsightTimeSelection(scope: .month, anchor: date(2026, 3, 18))
        XCTAssertEqual(monthSel.interval(calendar: calendar).start, date(2026, 3, 1, hour: 0))
        XCTAssertEqual(monthSel.interval(calendar: calendar).end, date(2026, 4, 1, hour: 0))
        XCTAssertEqual(monthSel.title(calendar: calendar), "2026年3月")
        XCTAssertEqual(monthSel.comparisonLabel, "去年同月")
        XCTAssertEqual(monthSel.comparisonInterval(calendar: calendar).start, date(2025, 3, 1, hour: 0))
        XCTAssertEqual(monthSel.shifted(by: -1, calendar: calendar).anchor, calendar.date(byAdding: .month, value: -1, to: date(2026, 3, 18)) ?? Date())
        XCTAssertFalse(monthSel.shifted(by: 1, calendar: calendar).canShiftForward(now: date(2026, 3, 20)), "3 月视图下不应再往后切到未来 4 月")

        let yearSel = InsightTimeSelection(scope: .year, anchor: date(2026, 7, 1))
        XCTAssertEqual(yearSel.interval(calendar: calendar).start, date(2026, 1, 1, hour: 0))
        XCTAssertEqual(yearSel.interval(calendar: calendar).end, date(2027, 1, 1, hour: 0))
        XCTAssertEqual(yearSel.comparisonInterval(calendar: calendar).start, date(2025, 1, 1, hour: 0))
        XCTAssertEqual(yearSel.title(calendar: calendar), "2026年")
        XCTAssertFalse(yearSel.canShiftForward(now: date(2026, 7, 1)), "今年不能再往后切到明年")
    }

    func testCustomRangeInclusiveDaysComparisonAndShift() {
        let sel = InsightTimeSelection(scope: .custom, anchor: date(2026, 3, 5), customStart: date(2026, 3, 5, hour: 10), customEnd: date(2026, 3, 10, hour: 16))
        let interval = sel.interval(calendar: calendar)
        XCTAssertEqual(interval.start, date(2026, 3, 5, hour: 0))
        XCTAssertEqual(interval.end, date(2026, 3, 11, hour: 0), "自定义结束日含当天（到次日 0 点）")
        XCTAssertEqual(interval.duration, 6 * 86_400, accuracy: 1)
        XCTAssertEqual(sel.comparisonInterval(calendar: calendar).duration, interval.duration, accuracy: 1)
        XCTAssertEqual(sel.comparisonInterval(calendar: calendar).end, interval.start, "上一区间与当前区间首尾相接不重叠")

        let shifted = sel.shifted(by: 1, calendar: calendar)
        XCTAssertEqual(shifted.customStart, date(2026, 3, 11, hour: 10))
        XCTAssertEqual(shifted.customEnd, date(2026, 3, 16, hour: 16))
        XCTAssertEqual(sel.title(calendar: calendar), "3/5 – 3/10")

        // 起止颠倒时自动纠正，不出现负区间
        let reversed = InsightTimeSelection(scope: .custom, anchor: date(2026, 3, 10), customStart: date(2026, 3, 10), customEnd: date(2026, 3, 3))
        XCTAssertEqual(reversed.interval(calendar: calendar).start, date(2026, 3, 3, hour: 0))
        XCTAssertGreaterThan(reversed.interval(calendar: calendar).end, reversed.interval(calendar: calendar).start)
    }

    // MARK: - 三口径展示收敛

    private func makeClaim() -> Claim {
        Claim(bookId: bookId, title: "测试报销", periodMonth: AppCalendar.monthKey(date(2026, 5, 1)))
    }

    func testCaliberVisibilityHidesAdvanceWhenNoAdvanceData() {
        let normal = Txn(bookId: bookId, type: .expense, amountMinor: 5_000, accountId: accountId, occurredAt: date(2026, 5, 5))
        XCTAssertFalse(StatsCaliberVisibility.hasAdvanceData(txns: [normal], claims: []))
        XCTAssertEqual(StatsCaliberVisibility.visibleCaliberOrder(hasAdvanceData: false), [.personal, .cashFlow])
        XCTAssertEqual(StatsCaliberVisibility.resolvedCaliber(.advance, hasAdvanceData: false), .personal)
        XCTAssertEqual(StatsCaliberVisibility.resolvedCaliber(.cashFlow, hasAdvanceData: false), .cashFlow)

        let reimb = Txn(bookId: bookId, type: .expense, amountMinor: 5_000, accountId: accountId, occurredAt: date(2026, 5, 5))
        reimb.isReimbursable = true
        XCTAssertTrue(StatsCaliberVisibility.hasAdvanceData(txns: [reimb], claims: []))

        let claim = makeClaim()
        XCTAssertTrue(StatsCaliberVisibility.hasAdvanceData(txns: [], claims: [claim]))
        XCTAssertEqual(StatsCaliberVisibility.visibleCaliberOrder(hasAdvanceData: true), [.personal, .cashFlow, .advance])
        XCTAssertEqual(StatsCaliberVisibility.resolvedCaliber(.advance, hasAdvanceData: true), .advance)
    }

    // MARK: - 趋势分桶与 StatsEngine 一致性

    func testYearTrendBucketsAreJanuaryToDecemberOfSelectedYearAndMatchStatsEngine() {
        let anchor = date(2026, 6, 15)
        let food = Category(bookId: bookId, name: "餐饮", kind: .expense)
        var txns: [Txn] = []
        for m in 1...12 {
            txns.append(Txn(bookId: bookId, type: .expense, amountMinor: Int64(m * 1_000), accountId: accountId, occurredAt: date(2026, m, 10), categoryId: food.id))
        }
        let interval = StatsEngine.yearInterval(2026, calendar: calendar)
        let buckets = InsightTrendMath.buckets(scope: .year, interval: interval, anchor: anchor, txns: txns, claims: [], caliber: .personal, trendMonths: 6)
        XCTAssertEqual(buckets.count, 12)
        for m in 1...12 {
            XCTAssertEqual(calendar.component(.month, from: buckets[m - 1].monthStart), m)
            XCTAssertEqual(buckets[m - 1].expenseMinor, Int64(m * 1_000), "分桶数字必须与 StatsEngine 口径完全一致")
        }
    }

    func testCustomShortRangeUsesDailyBucketsAndMatchesSummary() {
        let start = date(2026, 4, 1, hour: 0)
        let end = date(2026, 4, 11, hour: 0)
        let range = DateInterval(start: start, end: end)
        let txns = [
            Txn(bookId: bookId, type: .expense, amountMinor: 1_500, accountId: accountId, occurredAt: date(2026, 4, 1, hour: 9)),
            Txn(bookId: bookId, type: .expense, amountMinor: 2_500, accountId: accountId, occurredAt: date(2026, 4, 1, hour: 20)),
            Txn(bookId: bookId, type: .expense, amountMinor: 800, accountId: accountId, occurredAt: date(2026, 4, 5, hour: 12))
        ]
        XCTAssertTrue(InsightTrendMath.isDailyGranularity(scope: .custom, interval: range))
        let buckets = InsightTrendMath.buckets(scope: .custom, interval: range, anchor: start, txns: txns, claims: [], caliber: .cashFlow, trendMonths: 6)
        XCTAssertEqual(buckets.count, 10)
        XCTAssertEqual(buckets[0].expenseMinor, 4_000)
        XCTAssertEqual(buckets[4].expenseMinor, 800)
        XCTAssertEqual(buckets[2].expenseMinor, 0)
        let sum = buckets.reduce(Int64(0)) { $0 + $1.expenseMinor }
        XCTAssertEqual(sum, StatsEngine.summary(range: range, caliber: .cashFlow, txns: txns, claims: []).expenseMinor)
    }

    func testCustomLongRangeUsesMonthlyBucketsCappedAt24() {
        let start = date(2025, 1, 15, hour: 0)
        let end = date(2027, 3, 10, hour: 0)
        let range = DateInterval(start: start, end: end)
        XCTAssertFalse(InsightTrendMath.isDailyGranularity(scope: .custom, interval: range))
        let buckets = InsightTrendMath.buckets(scope: .custom, interval: range, anchor: start, txns: [], claims: [], caliber: .cashFlow, trendMonths: 6)
        XCTAssertEqual(buckets.count, 24, "跨年长区间按月分桶并封顶 24 桶防止柱子挤死")
    }

    // MARK: - 日历热力

    func testCalendarHeatmapWeekAlignmentAndCaliberConsistency() {
        let food = Category(bookId: bookId, name: "餐饮", kind: .expense)
        let month = date(2026, 6, 1)
        let day5 = date(2026, 6, 5, hour: 12)
        let e1 = Txn(bookId: bookId, type: .expense, amountMinor: 2_000, accountId: accountId, occurredAt: day5, categoryId: food.id)
        let reimb = Txn(bookId: bookId, type: .expense, amountMinor: 5_000, accountId: accountId, occurredAt: day5, categoryId: food.id)
        reimb.isReimbursable = true
        let claim = makeClaim()
        reimb.claimId = claim.id
        let refund = Txn(bookId: bookId, type: .income, amountMinor: 500, accountId: accountId, occurredAt: day5, categoryId: food.id)
        refund.refundOfTxnId = e1.id
        refund.categoryId = food.id

        let cells = CalendarHeatmapMath.cells(monthAnchor: month, txns: [e1, reimb, refund], claims: [claim], caliber: .cashFlow, now: day5, calendar: calendar)
        XCTAssertEqual(cells.count % 7, 0)
        XCTAssertTrue(cells.count >= 28 && cells.count <= 42)
        let firstRealIndex = cells.firstIndex { $0.day != nil } ?? -1
        let weekday = calendar.component(.weekday, from: month)
        let expectedPads = (weekday - calendar.firstWeekday + 7) % 7
        XCTAssertEqual(firstRealIndex, expectedPads, "1 号必须落在正确星期列（周一开头）")
        XCTAssertEqual(cells.filter { $0.day != nil }.count, 30, "6 月有 30 天")

        // 现金流口径：支出 2000 + 垫付 5000 - 退款 500 = 6500 分
        let dayCell = cells.first { $0.day.map { calendar.isDate($0, inSameDayAs: day5) } ?? false }
        XCTAssertEqual(dayCell?.expenseMinor, 6_500)

        // 个人消费口径：剔除待报销的 5000 垫付，只剩 2000 - 500 = 1500 分
        let personalCells = CalendarHeatmapMath.cells(monthAnchor: month, txns: [e1, reimb, refund], claims: [claim], caliber: .personal, now: day5, calendar: calendar)
        let personalDay = personalCells.first { $0.day.map { calendar.isDate($0, inSameDayAs: day5) } ?? false }
        XCTAssertEqual(personalDay?.expenseMinor, 1_500)
    }

    func testHeatLevelQuartiles() {
        XCTAssertEqual(CalendarHeatmapMath.level(expenseMinor: 0, maxExpenseMinor: 10_000), 0)
        XCTAssertEqual(CalendarHeatmapMath.level(expenseMinor: 100, maxExpenseMinor: 10_000), 1)
        XCTAssertEqual(CalendarHeatmapMath.level(expenseMinor: 2_500, maxExpenseMinor: 10_000), 1)
        XCTAssertEqual(CalendarHeatmapMath.level(expenseMinor: 2_501, maxExpenseMinor: 10_000), 2)
        XCTAssertEqual(CalendarHeatmapMath.level(expenseMinor: 5_001, maxExpenseMinor: 10_000), 3)
        XCTAssertEqual(CalendarHeatmapMath.level(expenseMinor: 10_000, maxExpenseMinor: 10_000), 4)
    }
}
