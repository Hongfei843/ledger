import XCTest
import Foundation
@testable import Ledger

/// 分类管理右列「本月金额 / N 笔」口径测试：只算本月、退款冲减原分类、笔数不重复算退款。
final class CategoryUsageServiceTests: XCTestCase {
    private let bookId = UUID()
    private let otherBookId = UUID()
    private let accountId = UUID()
    private let foodId = UUID()
    private let shoppingId = UUID()
    private let salaryId = UUID()

    private func date(_ month: Int, _ day: Int) -> Date {
        AppCalendar.gregorian.date(
            from: DateComponents(year: 2026, month: month, day: day, hour: 12)
        ) ?? Date()
    }

    private var period: DateInterval {
        BudgetService.monthRange(for: date(11, 15))
    }

    private func txn(
        _ type: TxnType,
        _ amount: Int64,
        _ categoryId: UUID?,
        _ month: Int,
        _ day: Int,
        source: TxnSource = .manual,
        in book: UUID? = nil
    ) -> Txn {
        Txn(
            bookId: book ?? bookId,
            type: type,
            amountMinor: amount,
            accountId: accountId,
            occurredAt: date(month, day),
            categoryId: categoryId,
            source: source
        )
    }

    func testCountsAndSumsOnlyCurrentMonthExpensesInCurrentBook() {
        let txns = [
            txn(.expense, 1_000, foodId, 11, 5),
            txn(.expense, 2_500, foodId, 11, 20),
            txn(.expense, 9_999, foodId, 10, 31),
            txn(.expense, 500, shoppingId, 11, 10),
            txn(.transfer, 3_000, nil, 11, 10),
            txn(.income, 10_000, salaryId, 11, 1),
            txn(.expense, 700, foodId, 11, 11, in: otherBookId)
        ]
        let usage = CategoryUsageService.monthlyUsage(txns: txns, period: period, bookId: bookId)
        XCTAssertEqual(usage[foodId], CategoryMonthUsage(spentMinor: 3_500, count: 2))
        XCTAssertEqual(usage[shoppingId], CategoryMonthUsage(spentMinor: 500, count: 1))
        XCTAssertNil(usage[salaryId])
    }

    func testSameMonthRefundReducesOriginalCategoryWithoutAddingCount() {
        let original = txn(.expense, 8_990, shoppingId, 11, 5)
        let refund = txn(.income, 3_000, nil, 11, 7)
        refund.refundOfTxnId = original.id
        let usage = CategoryUsageService.monthlyUsage(txns: [original, refund], period: period)
        XCTAssertEqual(usage[shoppingId], CategoryMonthUsage(spentMinor: 5_990, count: 1))
    }

    func testFullRefundShowsZeroMonthAmountButKeepsExpenseCount() {
        let original = txn(.expense, 8_990, shoppingId, 11, 5)
        let refund = txn(.income, 8_990, nil, 11, 7)
        refund.refundOfTxnId = original.id
        let usage = CategoryUsageService.monthlyUsage(txns: [original, refund], period: period)
        XCTAssertEqual(usage[shoppingId], CategoryMonthUsage(spentMinor: 0, count: 1))
    }

    func testCrossMonthRefundClampsMonthSpendAtZero() {
        let octoberExpense = txn(.expense, 5_000, foodId, 10, 28)
        let novemberRefund = txn(.income, 5_000, nil, 11, 2)
        novemberRefund.refundOfTxnId = octoberExpense.id
        let novemberExpense = txn(.expense, 1_200, foodId, 11, 10)
        let usage = CategoryUsageService.monthlyUsage(
            txns: [octoberExpense, novemberRefund, novemberExpense],
            period: period
        )
        XCTAssertEqual(usage[foodId], CategoryMonthUsage(spentMinor: 0, count: 1))
    }

    func testDeletedExpensesAndDeletedRefundsAreIgnored() {
        let deletedExpense = txn(.expense, 4_000, foodId, 11, 5)
        deletedExpense.deletedAt = Date()
        let liveExpense = txn(.expense, 1_000, foodId, 11, 6)
        let deletedRefund = txn(.income, 1_000, nil, 11, 7)
        deletedRefund.refundOfTxnId = liveExpense.id
        deletedRefund.deletedAt = Date()
        let usage = CategoryUsageService.monthlyUsage(
            txns: [deletedExpense, liveExpense, deletedRefund],
            period: period
        )
        XCTAssertEqual(usage[foodId], CategoryMonthUsage(spentMinor: 1_000, count: 1))
    }
}
