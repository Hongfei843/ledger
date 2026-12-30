import XCTest
import Foundation
@testable import Ledger

/// 数据健康度的判断逻辑：阈值、分数扣减、排序（严重问题在前）都必须可回归。
final class DataHealthReportTests: XCTestCase {
    private let bookId = UUID()
    private let cashId = UUID()
    private var calendar: Calendar { AppCalendar.gregorian }
    private let now = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-16，固定锚点

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: now) ?? now
    }

    private func makeAccount(
        _ name: String,
        type: AccountType = .cash,
        opening: Int64 = 0,
        reconciledDaysAgo: Int? = nil
    ) -> Account {
        let account = Account(bookId: bookId, name: name, type: type, openingBalanceMinor: opening)
        if let days = reconciledDaysAgo {
            account.lastReconciledAt = day(-days)
        }
        return account
    }

    private func makeTxn(
        _ amount: Int64,
        on date: Date,
        categoryId: UUID? = UUID(),
        note: String? = nil,
        reimb: Bool = false,
        claimId: UUID? = nil
    ) -> Txn {
        let txn = Txn(
            bookId: bookId,
            type: .expense,
            amountMinor: amount,
            accountId: cashId,
            occurredAt: date,
            categoryId: categoryId,
            note: note
        )
        txn.isReimbursable = reimb
        txn.claimId = claimId
        return txn
    }

    func testEmptyLedgerHasFullScoreAndNoIssue() {
        let report = DataHealthReport.make(
            txns: [], accounts: [], claims: [], statements: [], now: now
        )
        XCTAssertEqual(report.score, 100)
        XCTAssertTrue(report.issues.isEmpty)
        XCTAssertEqual(report.txnCount, 0)
    }

    func testStaleAccountsDeductTenEachCappedAtThirty() {
        let stale = makeAccount("现金", opening: 100_000, reconciledDaysAgo: 40)
        let fresh = makeAccount("储蓄卡", reconciledDaysAgo: 3)
        let report = DataHealthReport.make(
            txns: [], accounts: [stale, fresh], claims: [], statements: [], now: now
        )

        XCTAssertEqual(report.accountCount, 2)
        XCTAssertEqual(report.score, 90, "1 个未对账账户扣 10 分")
        XCTAssertEqual(report.issues.first?.id, "stale")

        let more = (0..<4).map { makeAccount("账户\($0)", opening: 10_000, reconciledDaysAgo: 60) }
        let capped = DataHealthReport.make(
            txns: [], accounts: more, claims: [], statements: [], now: now
        )
        XCTAssertEqual(capped.score, 70, "最多扣 30 分")
    }

    func testAccountWithNoBalanceAndNoTxnIsNotStale() {
        let idle = makeAccount("闲置卡", opening: 0, reconciledDaysAgo: nil)
        let report = DataHealthReport.make(
            txns: [], accounts: [idle], claims: [], statements: [], now: now
        )
        XCTAssertTrue(report.issues.isEmpty)
        XCTAssertEqual(report.score, 100)
    }

    func testOverdueReimbursementOnlyCountsDraftClaims() {
        let draft = Claim(bookId: bookId, title: "待提交", periodMonth: AppCalendar.monthKey(now))
        draft.status = .draft
        let submitted = Claim(bookId: bookId, title: "已提交", periodMonth: AppCalendar.monthKey(now))
        submitted.status = .submitted

        let oldDraft = makeTxn(30_000, on: day(-60), categoryId: UUID(), reimb: true, claimId: draft.id)
        let oldSubmitted = makeTxn(50_000, on: day(-60), categoryId: UUID(), reimb: true, claimId: submitted.id)
        let recent = makeTxn(10_000, on: day(-5), categoryId: UUID(), reimb: true, claimId: draft.id)

        let report = DataHealthReport.make(
            txns: [oldDraft, oldSubmitted, recent],
            accounts: [],
            claims: [draft, submitted],
            statements: [],
            now: now
        )
        let issue = report.issues.first { $0.id == "claim" }
        XCTAssertNotNil(issue)
        XCTAssertTrue(issue?.title.contains("1 笔垫付") ?? false, "已提交与近 45 天的不算超期")
        XCTAssertEqual(report.score, 85)
    }

    func testUnclassifiedRatioUsesFivePercentThreshold() {
        let plain = (0..<20).map { makeTxn(1_000, on: day(-$0), categoryId: nil) }
        let classified = (0..<20).map { makeTxn(1_000, on: day(-$0), categoryId: UUID()) }

        let tenth = DataHealthReport.make(
            txns: plain + Array(classified.prefix(20)), accounts: [], claims: [], statements: [], now: now
        )
        // 20/40 = 50% 未分类：既触发 5% 提示，也触发「过半无备注」
        XCTAssertTrue(tenth.issues.contains { $0.id == "uncategorized" })
        XCTAssertTrue(tenth.issues.contains { $0.id == "note" })
        // 未分类按比例最多扣 25 分；另外这 40 条两两同日同额同备注，还会被判成 20 组重复再扣 5 分。
        XCTAssertEqual(tenth.score, 100 - 25 - 5)
        XCTAssertTrue(tenth.issues.contains { $0.id == "duplicate" })

        let clean = (0..<25).map { makeTxn(1_000, on: day(-$0), categoryId: UUID(), note: "午饭") }
        let report = DataHealthReport.make(
            txns: clean, accounts: [], claims: [], statements: [], now: now
        )
        XCTAssertFalse(report.issues.contains { $0.id == "uncategorized" })
        XCTAssertEqual(report.issues.first?.id, "ok")
        XCTAssertEqual(report.score, 100)
    }

    func testDuplicateGroupsCountAndDeductFive() {
        let first = makeTxn(12_000, on: day(-1), note: "咖啡")
        let second = makeTxn(12_000, on: day(-1), note: "咖啡")
        let other = makeTxn(12_000, on: day(-1), note: "午餐")

        let report = DataHealthReport.make(
            txns: [first, second, other], accounts: [], claims: [], statements: [], now: now
        )
        let issue = report.issues.first { $0.id == "duplicate" }
        XCTAssertNotNil(issue)
        XCTAssertTrue(issue?.title.contains("1 组") ?? false)
        XCTAssertEqual(report.score, 95)
    }

    func testDeletedRecordsAreIgnoredEverywhere() {
        let alive = makeTxn(5_000, on: day(-1), note: "活着")
        let deleted = makeTxn(5_000, on: day(-1), note: "活着")
        deleted.deletedAt = now

        let report = DataHealthReport.make(
            txns: [alive, deleted], accounts: [], claims: [], statements: [], now: now
        )
        XCTAssertEqual(report.txnCount, 1)
        XCTAssertFalse(report.issues.contains { $0.id == "duplicate" })
    }

    func testOpenStatementAddsIssueAndDeductsTen() {
        let card = makeAccount("信用卡", type: .credit, reconciledDaysAgo: 1)
        let statement = Statement(
            accountId: card.id,
            periodMonth: "2027-01",
            billAmountMinor: 450_000,
            minimumPaymentMinor: 45_000,
            dueDate: day(14)
        )

        let report = DataHealthReport.make(
            txns: [], accounts: [card], claims: [], statements: [statement], now: now
        )
        XCTAssertTrue(report.issues.contains { $0.id == "statement" })
        XCTAssertEqual(report.score, 90)
    }

    func testOnlyCurrentBookIsInspected() {
        let otherBook = UUID()
        let mine = makeAccount("我的现金", opening: 100_000, reconciledDaysAgo: 90)
        let other = Account(bookId: otherBook, name: "别人的卡", type: .debit, openingBalanceMinor: 50_000)
        other.lastReconciledAt = day(-90)
        let otherTxn = Txn(
            bookId: otherBook,
            type: .expense,
            amountMinor: 9_900,
            accountId: other.id,
            occurredAt: day(-1),
            categoryId: nil
        )

        let all = DataHealthReport.make(
            txns: [otherTxn], accounts: [mine, other], claims: [], statements: [], now: now
        )
        XCTAssertEqual(all.accountCount, 2, "不传 bookId 时看全部账本")

        let scoped = DataHealthReport.make(
            txns: [otherTxn], accounts: [mine, other], claims: [], statements: [],
            bookId: bookId, now: now
        )
        XCTAssertEqual(scoped.accountCount, 1, "只统计当前账本的账户")
        XCTAssertEqual(scoped.txnCount, 0, "别的账本的流水不计入")
        XCTAssertEqual(scoped.issues.first?.id, "stale", "只剩我自己那个未对账账户")
        XCTAssertEqual(scoped.score, 90)
    }

    func testStatementOnlyCountsWhenItsAccountIsInScope() {
        let otherBook = UUID()
        let foreignCard = Account(bookId: otherBook, name: "外账信用卡", type: .credit, openingBalanceMinor: 0)
        let statement = Statement(
            accountId: foreignCard.id,
            periodMonth: "2027-01",
            billAmountMinor: 300_000,
            minimumPaymentMinor: 30_000,
            dueDate: day(10)
        )

        let scoped = DataHealthReport.make(
            txns: [], accounts: [], claims: [], statements: [statement], bookId: bookId, now: now
        )
        XCTAssertFalse(scoped.issues.contains { $0.id == "statement" })
        XCTAssertEqual(scoped.score, 100)
    }

    // MARK: - 升级自检（1.0.422）

    func testOrphanCategoryIsReported() {
        let account = makeAccount("现金", opening: 1_000)
        account.lastReconciledAt = now
        let kept = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        let missing = UUID()
        let txns = [
            makeTxn(1_000, on: day(-1), categoryId: kept.id, note: "面"),
            makeTxn(2_000, on: day(-2), categoryId: missing, note: "旧分类")
        ]

        let report = DataHealthReport.make(
            txns: txns,
            accounts: [account],
            claims: [],
            statements: [],
            bookId: bookId,
            categories: [kept],
            seedVersion: SeedData.currentVersion,
            targetSeedVersion: SeedData.currentVersion,
            now: now
        )

        let issue = report.issues.first { $0.id == "orphan-category" }
        XCTAssertNotNil(issue)
        XCTAssertEqual(issue?.title, "1 笔流水的分类已不存在")
        XCTAssertEqual(report.score, 99)
    }

    func testCategoriesNilSkipsOrphanCheck() {
        let account = makeAccount("现金", opening: 1_000)
        account.lastReconciledAt = now
        let txns = [makeTxn(1_000, on: day(-1), categoryId: UUID(), note: "面")]

        let report = DataHealthReport.make(
            txns: txns,
            accounts: [account],
            claims: [],
            statements: [],
            bookId: bookId,
            now: now
        )

        XCTAssertNil(report.issues.first { $0.id == "orphan-category" })
        XCTAssertEqual(report.score, 100)
    }

    func testPendingSeedUpgradeIsReportedWithoutLosingPoints() {
        let account = makeAccount("现金", opening: 1_000)
        account.lastReconciledAt = now
        let kept = Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense)
        let txns = [makeTxn(1_000, on: day(-1), categoryId: kept.id, note: "面")]

        let report = DataHealthReport.make(
            txns: txns,
            accounts: [account],
            claims: [],
            statements: [],
            bookId: bookId,
            categories: [kept],
            seedVersion: 9,
            targetSeedVersion: 11,
            now: now
        )

        let issue = report.issues.first { $0.id == "seed-upgrade" }
        XCTAssertNotNil(issue)
        XCTAssertEqual(issue?.level, .info)
        XCTAssertEqual(report.score, 100)
    }
}

