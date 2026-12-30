import XCTest
@testable import Ledger

final class SearchHistoryTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "ledger.tests.searchHistory"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testRecordKeepsNewestFirst() {
        SearchHistory.record("咖啡", defaults: defaults)
        SearchHistory.record("房租", defaults: defaults)
        XCTAssertEqual(SearchHistory.load(defaults: defaults), ["房租", "咖啡"])
    }

    func testRecordDeduplicatesCaseInsensitively() {
        SearchHistory.record("Starbucks", defaults: defaults)
        SearchHistory.record("starbucks", defaults: defaults)
        XCTAssertEqual(SearchHistory.load(defaults: defaults), ["starbucks"])
    }

    func testRecordCapsAtLimit() {
        for index in 0..<(SearchHistory.limit + 3) {
            SearchHistory.record("关键词\(index)", defaults: defaults)
        }
        let items = SearchHistory.load(defaults: defaults)
        XCTAssertEqual(items.count, SearchHistory.limit)
        XCTAssertEqual(items.first, "关键词\(SearchHistory.limit + 2)")
    }

    func testBlankKeywordIsIgnored() {
        SearchHistory.record("   ", defaults: defaults)
        XCTAssertTrue(SearchHistory.load(defaults: defaults).isEmpty)
    }

    func testRemoveAndClear() {
        SearchHistory.record("午餐", defaults: defaults)
        SearchHistory.record("打车", defaults: defaults)
        XCTAssertEqual(SearchHistory.remove("午餐", defaults: defaults), ["打车"])
        SearchHistory.clear(defaults: defaults)
        XCTAssertTrue(SearchHistory.load(defaults: defaults).isEmpty)
    }
}
