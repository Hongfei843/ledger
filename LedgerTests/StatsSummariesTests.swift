import XCTest
import Foundation
@testable import Ledger

/// 三口径合并实现（`StatsEngine.summaries`）与单口径实现（`StatsEngine.summary(_:caliber:)`）的等价性。
/// 这是批次 69 的核心正确性闸门：统计页一帧只遍历一次流水，前提是两套实现算出的数字完全一致。
final class StatsSummariesTests: XCTestCase {
    private let bookId = UUID()
    private let cashId = UUID()
    private let foodName = "餐饮"

    private var calendar: Calendar { AppCalendar.gregorian }

    /// 夹具锚点：本月 10 号 12:00。
    /// 直接用 `Date()` 做锚点会在每月 1 号翻车——`day(-1)` 会落到上个月，
    /// 落在区间外，断言里的金额就变成 0（CI 在 12-01 00:11Z 真实踩到过）。
    private var anchor: Date {
        let start = AppCalendar.startOfMonth(Date())
        let midMonth = calendar.date(byAdding: .day, value: 9, to: start) ?? start
        return calendar.date(byAdding: .hour, value: 12, to: midMonth) ?? midMonth
    }

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: anchor) ?? anchor
    }

    private func makeTxn(
        _ type: TxnType,
        _ amount: Int64,
        on date: Date,
        source: TxnSource = .manual,
        reimb: Bool = false,
        claimId: UUID? = nil,
        refundOf: UUID? = nil
    ) -> Txn {
        let txn = Txn(
            bookId: bookId,
            type: type,
            amountMinor: amount,
            accountId: cashId,
            occurredAt: date,
            categoryId: nil
        )
        txn.source = source
        txn.isReimbursable = reimb
        txn.claimId = claimId
        txn.refundOfTxnId = refundOf
        return txn
    }

    private func makeClaim(_ status: ClaimStatus) -> Claim {
        let claim = Claim(bookId: bookId, title: "报销单", periodMonth: AppCalendar.monthKey(Date()))
        claim.status = status
        return claim
    }

    private func assertEquivalent(
        _ txns: [Txn],
        _ claims: [Claim],
        range: DateInterval,
        _ label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let merged = StatsEngine.summaries(range: range, txns: txns, claims: claims)
        for caliber in StatsCaliber.allCases {
            let single = StatsEngine.summary(range: range, caliber: caliber, txns: txns, claims: claims)
            XCTAssertEqual(
                merged[caliber].incomeMinor,
                single.incomeMinor,
                "\(label) · \(caliber.displayName) 收入不一致",
                file: file,
                line: line
            )
            XCTAssertEqual(
                merged[caliber].expenseMinor,
                single.expenseMinor,
                "\(label) · \(caliber.displayName) 支出不一致",
                file: file,
                line: line
            )
            XCTAssertEqual(
                merged[caliber].pendingMinor,
                single.pendingMinor,
                "\(label) · \(caliber.displayName) 待报销不一致",
                file: file,
                line: line
            )
        }
    }

    private var thisMonth: DateInterval {
        AppCalendar.monthInterval(containing: anchor)
    }

    func testEmptyInputYieldsZeroSummaries() {
        let merged = StatsEngine.summaries(range: thisMonth, txns: [], claims: [])
        for caliber in StatsCaliber.allCases {
            XCTAssertEqual(merged[caliber].incomeMinor, 0)
            XCTAssertEqual(merged[caliber].expenseMinor, 0)
            XCTAssertEqual(merged[caliber].pendingMinor, 0)
        }
        assertEquivalent([], [], range: thisMonth, "空输入")
    }

    /// 覆盖四类容易漂移的样本：普通支出、待报销垫付、已到账垫付、退款、报销差额补记。
    func testMixedSamplesMatchSingleCaliber() {
        let draft = makeClaim(.draft)
        let reimbursed = makeClaim(.reimbursed)
        let closed = makeClaim(.closed)

        var txns: [Txn] = [
            makeTxn(.expense, 30_000, on: day(-2), reimb: true, claimId: draft.id),
            makeTxn(.expense, 12_000, on: day(-3), reimb: true, claimId: reimbursed.id),
            makeTxn(.expense, 8_000, on: day(-4), reimb: true, claimId: closed.id),
            makeTxn(.expense, 25_000, on: day(-1)),
            makeTxn(.income, 500_000, on: day(-5)),
            // 报销到账：不算新支出，个人口径里算「报销到账」那笔差额
            makeTxn(.expense, 15_000, on: day(-1), source: .reimbursement),
            // 报销收入：个人口径不算收入
            makeTxn(.income, 30_000, on: day(0), claimId: draft.id)
        ]
        let refundable = txns[3]
        txns.append(makeTxn(.income, 5_000, on: day(0), refundOf: refundable.id))

        assertEquivalent(txns, [draft, reimbursed, closed], range: thisMonth, "混合样本")
    }

    /// 跨月退款：退款落在本月，原支出在上月。支出在到账月冲减，但待报销不能倒扣上月。
    func testRefundFromPreviousMonth() {
        let draft = makeClaim(.draft)
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: anchor) ?? anchor
        let original = makeTxn(.expense, 40_000, on: lastMonth, reimb: true, claimId: draft.id)
        let refund = makeTxn(.income, 10_000, on: day(0), refundOf: original.id)
        let txns = [original, refund]

        assertEquivalent(txns, [draft], range: thisMonth, "跨月退款")

        let merged = StatsEngine.summaries(range: thisMonth, txns: txns, claims: [draft])
        // 原支出不在本月，退款本月到账 → 现金流口径本月支出被冲成 0（不出现负数）
        XCTAssertEqual(merged.cashFlow.expenseMinor, 0)
        XCTAssertEqual(merged.cashFlow.incomeMinor, 0)
        // 待报销仍是上月时点的净额，不能被本月退款倒扣
        XCTAssertEqual(merged.cashFlow.pendingMinor, 0)
    }

    /// 已软删的流水两边都不算。
    func testDeletedTxnIgnoredByBothImplementations() {
        let deleted = makeTxn(.expense, 9_900, on: day(-1))
        deleted.deletedAt = Date()
        let alive = makeTxn(.expense, 1_100, on: day(-1))
        let txns = [deleted, alive]

        assertEquivalent(txns, [], range: thisMonth, "软删样本")
        let merged = StatsEngine.summaries(range: thisMonth, txns: txns, claims: [])
        XCTAssertEqual(merged.personal.expenseMinor, 1_100)
    }

    /// 退款原支出已删时，退款既不冲减也不算收入。
    func testRefundWithDeletedOriginalIsIgnored() {
        let original = makeTxn(.expense, 20_000, on: day(-1))
        original.deletedAt = Date()
        let refund = makeTxn(.income, 20_000, on: day(0), refundOf: original.id)
        let txns = [original, refund]

        assertEquivalent(txns, [], range: thisMonth, "原支出已删")
        let merged = StatsEngine.summaries(range: thisMonth, txns: txns, claims: [])
        XCTAssertEqual(merged.cashFlow.expenseMinor, 0)
        XCTAssertEqual(merged.cashFlow.incomeMinor, 0)
    }
}
