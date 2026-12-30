import XCTest
@testable import Ledger

/// N-10 编辑快照 + P2-12 报销跟进提醒的纯逻辑测试。
final class UndoAndReminderTests: XCTestCase {
    private let bookId = UUID()

    func testTxnEditSnapshotRestoresEditableFields() {
        let oldAccount = UUID()
        let oldCounter = UUID()
        let oldCategory = UUID()
        let oldClaim = UUID()
        let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
        let txn = Txn(
            bookId: bookId,
            type: .expense,
            amountMinor: 12_300,
            accountId: oldAccount,
            occurredAt: oldDate,
            categoryId: oldCategory,
            counterAccountId: oldCounter,
            payee: "咖啡店",
            note: "拿铁"
        )
        txn.isReimbursable = true
        txn.claimId = oldClaim

        let snapshot = TxnEditSnapshot(txn: txn)
        txn.type = .transfer
        txn.amountMinor = 99_900
        txn.accountId = UUID()
        txn.counterAccountId = UUID()
        txn.categoryId = nil
        txn.payee = "改过的商家"
        txn.note = nil
        txn.occurredAt = Date()
        txn.isReimbursable = false
        txn.claimId = nil

        snapshot.apply(to: txn)
        XCTAssertEqual(txn.type, .expense)
        XCTAssertEqual(txn.amountMinor, 12_300)
        XCTAssertEqual(txn.accountId, oldAccount)
        XCTAssertEqual(txn.counterAccountId, oldCounter)
        XCTAssertEqual(txn.categoryId, oldCategory)
        XCTAssertEqual(txn.payee, "咖啡店")
        XCTAssertEqual(txn.note, "拿铁")
        XCTAssertEqual(txn.occurredAt, oldDate)
        XCTAssertTrue(txn.isReimbursable)
        XCTAssertEqual(txn.claimId, oldClaim)
    }

    func testClaimReminderDefaultFireDateIsThreeDaysLaterAtNine() {
        let calendar = AppCalendar.gregorian
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 15, minute: 30))!
        let fire = ClaimReminderPlanner.defaultFireDate(now: now, calendar: calendar)
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 12)
        XCTAssertEqual(comps.day, 24)
        XCTAssertEqual(comps.hour, 9)
        XCTAssertEqual(comps.minute, 0)
    }

    func testClaimReminderPlannerSkipsPastAndRespectsPrivacyLock() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let id = UUID()
        XCTAssertNil(
            ClaimReminderPlanner.plan(claimId: id, title: "12 月报销", fireDate: now.addingTimeInterval(-1), now: now, locked: false)
        )
        let open = ClaimReminderPlanner.plan(claimId: id, title: "12 月报销", fireDate: now.addingTimeInterval(3600), now: now, locked: false)
        XCTAssertEqual(open?.identifier, "claim-\(id.uuidString)")
        XCTAssertTrue(open?.title.contains("12 月报销") == true)
        let locked = ClaimReminderPlanner.plan(claimId: id, title: "12 月报销", fireDate: now.addingTimeInterval(3600), now: now, locked: true)
        XCTAssertFalse(locked?.title.contains("12 月报销") ?? true, "开启应用锁后通知文案不能带报销单标题")
        XCTAssertFalse(locked?.body.contains("12 月报销") ?? true)
    }

    func testClaimReminderStoreToggleAndCancel() {
        let suiteName = "ClaimReminderStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let id = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertFalse(ClaimReminderStore.isScheduled(id, now: now, defaults: defaults))
        let fire = ClaimReminderStore.toggle(claimId: id, now: now, defaults: defaults)
        XCTAssertNotNil(fire)
        XCTAssertTrue(ClaimReminderStore.isScheduled(id, now: now, defaults: defaults))
        XCTAssertNil(ClaimReminderStore.toggle(claimId: id, now: now, defaults: defaults), "再点一次应取消")
        XCTAssertFalse(ClaimReminderStore.isScheduled(id, now: now, defaults: defaults))

        ClaimReminderStore.toggle(claimId: id, now: now, defaults: defaults)
        ClaimReminderStore.cancel(claimId: id, defaults: defaults)
        XCTAssertNil(ClaimReminderStore.fireDate(for: id, defaults: defaults))
    }
}