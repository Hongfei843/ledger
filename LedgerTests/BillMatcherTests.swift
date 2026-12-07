import XCTest
import Foundation
@testable import Ledger

/// 账单比对（BillMatcher）的行为契约：
/// 同方向 + 同金额 + 日期在窗口内才算匹配，且一对一消耗；
/// 「多记」只在账单覆盖的时间范围里判断，不能把历史全算进来。
final class BillMatcherTests: XCTestCase {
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

    private func row(_ amount: Int64, _ day: Int, income: Bool = false) -> BillRow {
        BillRow(
            occurredAt: date(2026, 11, day),
            amountMinor: amount,
            isIncome: income,
            counterparty: "对方",
            subject: "摘要",
            externalId: nil,
            rawLine: "原始行"
        )
    }

    private func txn(_ amount: Int64, _ day: Int, hour: Int = 12,
                     type: TxnType = .expense, deleted: Bool = false) -> Txn {
        let t = Txn(
            bookId: bookId,
            type: type,
            amountMinor: amount,
            accountId: accountId,
            occurredAt: date(2026, 11, day, hour: hour)
        )
        if deleted { t.deletedAt = date(2026, 11, 30) }
        return t
    }

    func testExactMatchCountsBothSides() {
        let result = BillMatcher.compare(
            rows: [row(3800, 23)],
            transactions: [txn(3800, 23)]
        )
        XCTAssertEqual(result.totalRows, 1)
        XCTAssertEqual(result.matchedCount, 1)
        XCTAssertTrue(result.missing.isEmpty)
        XCTAssertTrue(result.extra.isEmpty)
    }

    func testOneDayDriftStillMatchesButTwoDaysDoesNot() {
        let within = BillMatcher.compare(
            rows: [row(3800, 23)],
            transactions: [txn(3800, 24)]
        )
        XCTAssertEqual(within.matchedCount, 1)

        let beyond = BillMatcher.compare(
            rows: [row(3800, 23)],
            transactions: [txn(3800, 25)]
        )
        XCTAssertEqual(beyond.matchedCount, 0)
        XCTAssertEqual(beyond.missing.count, 1)
    }

    func testClosestDayWinsWhenTwoCandidatesExist() {
        let result = BillMatcher.compare(
            rows: [row(1000, 20)],
            transactions: [txn(1000, 21), txn(1000, 20, hour: 20)]
        )
        XCTAssertEqual(result.matchedCount, 1)
        XCTAssertEqual(result.extra.count, 1)
        // 同一天的候选优先被消耗，次日那笔留作「多记」
        XCTAssertEqual(result.extra.first?.occurredAt, date(2026, 11, 21))
    }

    func testTwoRowsCannotConsumeTheSameTxn() {
        let result = BillMatcher.compare(
            rows: [row(1000, 20), row(1000, 20)],
            transactions: [txn(1000, 20)]
        )
        XCTAssertEqual(result.matchedCount, 1)
        XCTAssertEqual(result.missing.count, 1)
        XCTAssertTrue(result.extra.isEmpty)
    }

    func testDirectionMustMatch() {
        let result = BillMatcher.compare(
            rows: [row(1000, 20, income: true)],
            transactions: [txn(1000, 20, type: .expense)]
        )
        XCTAssertEqual(result.matchedCount, 0)
        XCTAssertEqual(result.missing.count, 1)
    }

    func testDeletedIgnoredButTransfersCountAsRecorded() {
        // 导入会把还款、提现、零钱互转记成转账；这类行如果被当成「没记过」，
        // 每次比对都会重新报一遍缺，用户看到的就是「导入过的账单还在提示补录」。
        let result = BillMatcher.compare(
            rows: [row(1000, 20)],
            transactions: [
                txn(1000, 20, deleted: true),
                txn(1000, 20, type: .transfer)
            ]
        )
        XCTAssertEqual(result.matchedCount, 1)
        // 只有一行账单，被转账认掉；被软删的那笔不参与匹配，也不会凭空多出一条漏记。
        XCTAssertEqual(result.missing.count, 0)
        XCTAssertTrue(result.extra.isEmpty)
    }

    func testExtraOnlyWithinFileCoverage() {
        let rows = [row(1000, 10), row(2000, 20)]
        let result = BillMatcher.compare(
            rows: rows,
            transactions: [
                txn(1000, 10),
                txn(2000, 20),
                txn(999, 15),    // 范围内、账单没有 → 多记
                txn(8888, 3)     // 范围外（10 号之前），不该算多记
            ]
        )
        XCTAssertEqual(result.matchedCount, 2)
        XCTAssertEqual(result.extra.count, 1)
        XCTAssertEqual(result.extra.first?.amountMinor, 999)
    }

    func testEmptyRowsProducesNothing() {
        let result = BillMatcher.compare(rows: [], transactions: [txn(1000, 20)])
        XCTAssertEqual(result.totalRows, 0)
        XCTAssertEqual(result.matchedCount, 0)
        XCTAssertTrue(result.missing.isEmpty)
        XCTAssertTrue(result.extra.isEmpty)
    }
}
