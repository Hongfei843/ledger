import XCTest
import Foundation
@testable import Ledger

/// 报销月报（`ClaimReportBuilder`）的口径契约：
/// 垫付一律用净额（扣掉退款）、到账计入实际到账月份、未到账余额只算没核销的单，
/// 超期判定是「>45 天且没挂单或挂的是草稿单」，导出的 CSV 必须能安全处理逗号与引号。
final class ClaimReportTests: XCTestCase {
    private let bookId = UUID()
    private let accountId = UUID()

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        return AppCalendar.gregorian.date(from: comps)!
    }

    private func makeClaim(_ title: String, monthKey: String, status: ClaimStatus = .draft) -> Claim {
        let claim = Claim(bookId: bookId, title: title, periodMonth: monthKey)
        claim.status = status
        return claim
    }

    @discardableResult
    private func makeTxn(_ amount: Int64, day: Int, reimbursable: Bool = true,
                         claimId: UUID? = nil, categoryId: UUID? = nil,
                         type: TxnType = .expense, month: Int = 11) -> Txn {
        let txn = Txn(
            bookId: bookId,
            type: type,
            amountMinor: amount,
            accountId: accountId,
            occurredAt: date(2026, month, day),
            categoryId: categoryId
        )
        txn.isReimbursable = reimbursable
        txn.claimId = claimId
        return txn
    }

    private func makeRefund(of original: Txn, amount: Int64, day: Int) -> Txn {
        let refund = Txn(
            bookId: bookId,
            type: .income,
            amountMinor: amount,
            accountId: accountId,
            occurredAt: date(2026, 11, day)
        )
        refund.refundOfTxnId = original.id
        return refund
    }

    func testAdvanceUsesNetOfRefunds() {
        let txn = makeTxn(10000, day: 5)
        let refund = makeRefund(of: txn, amount: 3000, day: 8)
        let report = ClaimReportBuilder.build(
            monthAnchor: date(2026, 11, 15),
            claims: [],
            txns: [txn, refund],
            categories: []
        )
        XCTAssertEqual(report.monthKey, "2026-11")
        XCTAssertEqual(report.advanceCount, 1)
        XCTAssertEqual(report.advanceMinor, 7000)
        XCTAssertFalse(report.hasData == false)
    }

    func testNonReimbursableExpenseIsNotAnAdvance() {
        let personal = makeTxn(5000, day: 5, reimbursable: false)
        let report = ClaimReportBuilder.build(
            monthAnchor: date(2026, 11, 15),
            claims: [],
            txns: [personal],
            categories: []
        )
        XCTAssertEqual(report.advanceCount, 0)
        XCTAssertEqual(report.advanceMinor, 0)
        XCTAssertFalse(report.hasData)
    }

    func testSubmittedTotalOnlyCountsSubmittedClaims() {
        let submitted = makeClaim("十月差旅", monthKey: "2026-11", status: .submitted)
        submitted.submittedAt = date(2026, 11, 12)
        let draft = makeClaim("还没交", monthKey: "2026-11", status: .draft)

        let txns = [
            makeTxn(10000, day: 5, claimId: submitted.id),
            makeTxn(2000, day: 15, claimId: draft.id)
        ]
        let report = ClaimReportBuilder.build(
            monthAnchor: date(2026, 11, 20),
            claims: [submitted, draft],
            txns: txns,
            categories: []
        )
        XCTAssertEqual(report.submittedMinor, 10000)
        XCTAssertEqual(report.advanceMinor, 12000)
        XCTAssertEqual(report.claims.count, 2)
    }

    func testReceivedCountsInArrivalMonthNotPeriodMonth() {
        let claim = makeClaim("跨月到账", monthKey: "2026-10", status: .reimbursed)
        claim.submittedAt = date(2026, 10, 20)
        claim.reimbursedAt = date(2026, 11, 3)
        claim.receivedAmountMinor = 8000

        let txn = makeTxn(8000, day: 18, claimId: claim.id, month: 10)
        // 11 月月报：到账算 11 月；垫付那笔是 10 月的，不算本月垫付
        let november = ClaimReportBuilder.build(
            monthAnchor: date(2026, 11, 15),
            claims: [claim],
            txns: [txn],
            categories: []
        )
        XCTAssertEqual(november.receivedMinor, 8000)
        XCTAssertEqual(november.advanceCount, 0)
        XCTAssertEqual(november.submittedMinor, 0)

        let october = ClaimReportBuilder.build(
            monthAnchor: date(2026, 10, 28),
            claims: [claim],
            txns: [txn],
            categories: []
        )
        XCTAssertEqual(october.advanceMinor, 8000)
        XCTAssertEqual(october.submittedMinor, 8000)
        XCTAssertEqual(october.receivedMinor, 0)
    }

    func testOutstandingIsTotalMinusReceivedAndNeverNegative() {
        let partially = makeClaim("部分到账", monthKey: "2026-11", status: .submitted)
        partially.receivedAmountMinor = 3000
        let settled = makeClaim("已到账", monthKey: "2026-11", status: .reimbursed)
        settled.receivedAmountMinor = 5000

        let txns = [
            makeTxn(10000, day: 5, claimId: partially.id),
            makeTxn(5000, day: 6, claimId: settled.id)
        ]
        let report = ClaimReportBuilder.build(
            monthAnchor: date(2026, 11, 20),
            claims: [partially, settled],
            txns: txns,
            categories: []
        )
        XCTAssertEqual(report.outstandingMinor, 7000)
    }

    func testCategoryTotalsIncludeUncategorizedAndSortDescending() {
        let food = Category(bookId: bookId, name: "餐饮", kind: .expense, iconEmoji: "🍜", colorHex: "B4644A", sortOrder: 10)
        let txns = [
            makeTxn(2000, day: 5, categoryId: food.id),
            makeTxn(5000, day: 6, categoryId: food.id),
            makeTxn(1000, day: 7, categoryId: nil)
        ]
        let report = ClaimReportBuilder.build(
            monthAnchor: date(2026, 11, 20),
            claims: [],
            txns: txns,
            categories: [food]
        )
        XCTAssertEqual(report.categoryTotals.count, 2)
        XCTAssertEqual(report.categoryTotals.first?.name, "餐饮")
        XCTAssertEqual(report.categoryTotals.first?.amountMinor, 7000)
        XCTAssertEqual(report.categoryTotals.last?.name, "未分类")
        XCTAssertEqual(report.categoryTotals.last?.amountMinor, 1000)
    }

    func testOverdueOnlyForOldUnsubmittedItems() {
        let now = Date()
        let old = Txn(
            bookId: bookId,
            type: .expense,
            amountMinor: 4000,
            accountId: accountId,
            occurredAt: AppCalendar.gregorian.date(byAdding: .day, value: -50, to: now)!
        )
        old.isReimbursable = true

        let fresh = Txn(
            bookId: bookId,
            type: .expense,
            amountMinor: 6000,
            accountId: accountId,
            occurredAt: AppCalendar.gregorian.date(byAdding: .day, value: -3, to: now)!
        )
        fresh.isReimbursable = true

        let draftClaim = makeClaim("拖着没交", monthKey: AppCalendar.monthKey(now), status: .draft)
        let oldWithDraft = Txn(
            bookId: bookId,
            type: .expense,
            amountMinor: 2000,
            accountId: accountId,
            occurredAt: AppCalendar.gregorian.date(byAdding: .day, value: -60, to: now)!
        )
        oldWithDraft.isReimbursable = true
        oldWithDraft.claimId = draftClaim.id

        let report = ClaimReportBuilder.build(
            monthAnchor: now,
            claims: [draftClaim],
            txns: [old, fresh, oldWithDraft],
            categories: []
        )
        XCTAssertEqual(report.overdueItems.count, 2)
    }

    func testAverageDaysAndCSVEscaping() {
        let claim = makeClaim("客户A, 差旅 \"上海\"", monthKey: "2026-11", status: .reimbursed)
        claim.submittedAt = date(2026, 11, 1)
        claim.reimbursedAt = date(2026, 11, 11)
        claim.receivedAmountMinor = 9000

        let txn = makeTxn(9000, day: 1, claimId: claim.id)
        let report = ClaimReportBuilder.build(
            monthAnchor: date(2026, 11, 15),
            claims: [claim],
            txns: [txn],
            categories: []
        )
        XCTAssertEqual(report.averageDays, 10)

        let csv = ClaimReportBuilder.csv(report)
        XCTAssertTrue(csv.contains("报销月报,2026-11"))
        XCTAssertTrue(csv.contains("\"客户A, 差旅 \"\"上海\"\"\""), "标题里的逗号和引号必须被正确转义")
        XCTAssertTrue(csv.contains("平均回款天数,10"))
    }

    /// 用户会把导出的 CSV 直接丢进 Excel/Numbers：区块顺序和列顺序是硬契约。
    /// 改了列顺序，用户存好的模板列就对不上，等于静默破坏他的表格。
    func testCSVSectionAndColumnOrderIsStable() {
        let food = Category(bookId: bookId, name: "餐饮", kind: .expense, iconEmoji: "🍜", colorHex: "B4644A", sortOrder: 10)
        let claim = makeClaim("差旅", monthKey: "2026-11", status: .submitted)
        claim.submittedAt = date(2026, 11, 12)
        let txns = [
            makeTxn(2000, day: 5, claimId: claim.id, categoryId: food.id),
            makeTxn(3000, day: 6, categoryId: food.id),
            makeTxn(4000, day: 1, month: 9)
        ]
        let report = ClaimReportBuilder.build(
            monthAnchor: date(2026, 11, 20),
            claims: [claim],
            txns: txns,
            categories: [food]
        )
        let lines = ClaimReportBuilder.csv(report).components(separatedBy: "\n")

        XCTAssertEqual(lines.first, "报销月报,2026-11")

        let headers = [
            "项目,数值",
            "分类,金额",
            "标题,笔数,合计,状态,提交日,到账日,回款天数",
            "日期,金额,备注"
        ]
        var positions: [Int] = []
        for header in headers {
            guard let index = lines.firstIndex(of: header) else {
                return XCTFail("CSV 缺少固定表头：\(header)")
            }
            positions.append(index)
        }
        XCTAssertEqual(positions, positions.sorted(), "四个区块的先后顺序不能变")

        // 摘要区是 A 列名目、B 列数值；这两行同时钉住「笔数取净额」和「金额用分转元」
        XCTAssertTrue(lines.contains("本月垫付笔数,2"))
        XCTAssertTrue(lines.contains("本月垫付金额,50.00"))
        XCTAssertTrue(lines.contains("已提交金额,20.00"))
    }

    /// 金额过千时也必须是一个字段：`formatPlain` 会写出 `1,000.00`，把 CSV 列拆开。
    func testCSVAmountsNeverContainThousandsSeparator() {
        let claim = makeClaim("出差", monthKey: "2026-11", status: .submitted)
        claim.submittedAt = date(2026, 11, 10)
        let txns = [makeTxn(123_456, day: 8)]
        let report = ClaimReportBuilder.build(
            monthAnchor: date(2026, 11, 20),
            claims: [claim],
            txns: txns,
            categories: []
        )
        let lines = ClaimReportBuilder.csv(report).components(separatedBy: "\n")
        XCTAssertTrue(lines.contains("本月垫付金额,1234.56"), "超过一千也不能出现千分位")
        XCTAssertFalse(lines.contains { $0.hasPrefix("本月垫付金额,1,") }, "出现逗号说明列被拆开了")
    }
}
