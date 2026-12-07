import XCTest
@testable import Ledger

/// 忽略集合的分隔符必须能装下含 "|" 的 key，否则「这些不是重复」永远记不住。
final class DuplicateIgnoreStoreTests: XCTestCase {
    private let key = "20261203|expense|4500|user|account|note"

    func testKeyWithPipeSurvivesRoundTrip() {
        let raw = DuplicateIgnoreStore.adding(key, to: "")
        XCTAssertEqual(DuplicateIgnoreStore.keys(from: raw), [key])
    }

    func testAddingTwiceDoesNotGrow() {
        let first = DuplicateIgnoreStore.adding(key, to: "")
        let second = DuplicateIgnoreStore.adding(key, to: first)
        XCTAssertEqual(DuplicateIgnoreStore.keys(from: second).count, 1)
    }

    func testLegacyPipeJoinedValueIsNotMistakenForKeys() {
        // 旧版本用 "|" 拼接，读回来会是 6 段碎片；升级后应当视为「没有忽略任何组」。
        let legacy = "20261203|expense|4500"
        let keys = DuplicateIgnoreStore.keys(from: legacy)
        XCTAssertFalse(keys.contains(key))
    }

    func testEmptyAndBlank() {
        XCTAssertTrue(DuplicateIgnoreStore.keys(from: "").isEmpty)
        XCTAssertEqual(DuplicateIgnoreStore.raw(from: []), "")
    }
}
