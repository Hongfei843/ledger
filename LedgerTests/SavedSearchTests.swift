import XCTest
@testable import Ledger

final class SavedSearchTests: XCTestCase {
    func testAutoNamePrefersKeywordThenTypeThenTime() {
        var criteria = TxnSearchCriteria()
        criteria.keyword = "  兰州拉面  "
        XCTAssertEqual(SavedSearch(criteria: criteria).name, "兰州拉面")

        criteria.keyword = ""
        criteria.types = [.income]
        XCTAssertEqual(SavedSearch(criteria: criteria).name, "收入")

        criteria.types = []
        criteria.onlyReimbursable = true
        XCTAssertEqual(SavedSearch(criteria: criteria).name, "待报销")

        criteria.onlyReimbursable = false
        criteria.dateScope = .last30Days
        XCTAssertEqual(SavedSearch(criteria: criteria).name, "近 30 天")

        XCTAssertEqual(SavedSearch(criteria: TxnSearchCriteria()).name, "全部记录")
    }

    func testExplicitNameWins() {
        var criteria = TxnSearchCriteria()
        criteria.keyword = "咖啡"
        XCTAssertEqual(SavedSearch(criteria: criteria, name: "  每日咖啡 ").name, "每日咖啡")
    }

    func testRoundTripRestoresEveryCondition() {
        var criteria = TxnSearchCriteria()
        criteria.keyword = "地铁"
        criteria.types = [.expense, .transfer]
        criteria.accountId = UUID()
        criteria.categoryId = UUID()
        criteria.onlyReimbursable = true
        criteria.minAmountMinor = 1_000
        criteria.maxAmountMinor = 50_000
        criteria.dateScope = .thisMonth

        let saved = SavedSearch(criteria: criteria)
        var restored = TxnSearchCriteria()
        saved.apply(to: &restored)

        XCTAssertEqual(restored.keyword, "地铁")
        XCTAssertEqual(restored.types, [.expense, .transfer])
        XCTAssertEqual(restored.accountId, criteria.accountId)
        XCTAssertEqual(restored.categoryId, criteria.categoryId)
        XCTAssertTrue(restored.onlyReimbursable)
        XCTAssertEqual(restored.minAmountMinor, 1_000)
        XCTAssertEqual(restored.maxAmountMinor, 50_000)
        XCTAssertEqual(restored.dateScope, .thisMonth)
    }

    func testCodableKeepsUUIDAndTypes() throws {
        var criteria = TxnSearchCriteria()
        criteria.types = [.income]
        let saved = SavedSearch(criteria: criteria)
        let data = try JSONEncoder().encode([saved])
        let decoded = try JSONDecoder().decode([SavedSearch].self, from: data)
        XCTAssertEqual(decoded.first?.id, saved.id)
        XCTAssertEqual(decoded.first?.types, ["income"])
    }

    func testAddingReplacesSameNameAndKeepsNewestFirst() {
        let first = SavedSearch(criteria: TxnSearchCriteria(), name: "A")
        let second = SavedSearch(criteria: TxnSearchCriteria(), name: "B")
        let replacement = SavedSearch(criteria: TxnSearchCriteria(), name: "A")
        let list = SavedSearchStore.adding(second, to: SavedSearchStore.adding(first, to: []))
        let next = SavedSearchStore.adding(replacement, to: list)
        XCTAssertEqual(next.map(\.name), ["A", "B"])
        XCTAssertEqual(next.first?.id, replacement.id)
    }

    func testLimitAndRemoval() {
        var list: [SavedSearch] = []
        for index in 0..<(SavedSearchStore.limit + 3) {
            list = SavedSearchStore.adding(SavedSearch(criteria: TxnSearchCriteria(), name: "S\(index)"), to: list)
        }
        XCTAssertEqual(list.count, SavedSearchStore.limit)
        XCTAssertEqual(list.first?.name, "S10")
        let removed = SavedSearchStore.remove(list[0].id, from: list)
        XCTAssertEqual(removed.count, SavedSearchStore.limit - 1)
        XCTAssertFalse(removed.contains { $0.id == list[0].id })
    }
}
