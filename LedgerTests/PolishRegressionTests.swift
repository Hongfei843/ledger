import XCTest
@testable import Ledger

/// 1.0.510 复审 P2 的纯逻辑回归：账户搜索/分组、次要字段摘要、年报月轴。
final class PolishRegressionTests: XCTestCase {
    private let bookId = UUID()

    private func account(_ name: String, type: AccountType = .debit, sortOrder: Int = 0) -> Account {
        Account(bookId: bookId, name: name, type: type, sortOrder: sortOrder)
    }

    func testFilterAccountsMatchesNameAndTypeAndTrimsKeyword() {
        let cash = account("现金")
        let credit = account("旅行卡", type: .credit)
        let all = [cash, credit]

        XCTAssertEqual(AccountUsageService.filterAccounts(all, keyword: "  现金 ").map(\.id), [cash.id])
        XCTAssertEqual(AccountUsageService.filterAccounts(all, keyword: "信用卡").map(\.id), [credit.id])
        XCTAssertEqual(AccountUsageService.filterAccounts(all, keyword: "不存在的账户").count, 0)
        XCTAssertEqual(AccountUsageService.filterAccounts(all, keyword: "   ").map(\.id), all.map(\.id))
    }

    func testPickerGroupsSplitAssetsAndLiabilitiesWithoutEmptyGroups() {
        let cash = account("现金", sortOrder: 1)
        let credit = account("信用卡", type: .credit, sortOrder: 2)
        let loan = account("消费贷", type: .loan, sortOrder: 3)

        let assetsOnly = AccountUsageService.pickerGroups([cash])
        XCTAssertEqual(assetsOnly.map { $0.title }, ["资产与现金"])
        XCTAssertEqual(assetsOnly.first?.accounts.map(\.id), [cash.id])

        let mixed = AccountUsageService.pickerGroups([credit, cash, loan])
        XCTAssertEqual(mixed.map { $0.title }, ["资产与现金", "信用与负债"])
        XCTAssertEqual(mixed[0].accounts.map(\.id), [cash.id])
        XCTAssertEqual(mixed[1].accounts.map(\.id), [credit.id, loan.id])

        let liabilitiesOnly = AccountUsageService.pickerGroups([credit])
        XCTAssertEqual(liabilitiesOnly.map { $0.title }, ["信用与负债"])
    }

    func testEntryFormSummaryShowsPlaceholderAndJoinsFilledFields() {
        XCTAssertEqual(EntryFormSummary.text(payee: "", note: "", subcategory: nil), EntryFormSummary.placeholder)
        XCTAssertEqual(EntryFormSummary.text(payee: "咖啡店", note: "拿铁", subcategory: nil), "咖啡店 · 拿铁")
        XCTAssertEqual(EntryFormSummary.text(payee: "", note: "早餐 · 包子", subcategory: "早餐"), "早餐 · 包子")
        XCTAssertEqual(EntryFormSummary.text(payee: "", note: "", subcategory: "早餐"), "早餐")
    }

    func testYearMonthAxisAddsJanuaryLabelOnlyWhenJanuaryHasExpense() {
        XCTAssertEqual(YearOverviewView.monthAxisValues(hasJanuaryExpense: false), [2, 4, 6, 8, 10, 12])
        XCTAssertEqual(YearOverviewView.monthAxisValues(hasJanuaryExpense: true), [1, 4, 6, 8, 10, 12])
    }
}