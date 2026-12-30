import XCTest
import SwiftData
@testable import Ledger

/// 规则冻结提案存储、批准后写库与「confirmed 永不覆盖」接线（DEF-13）。
final class MerchantRuleProposalWiringTests: XCTestCase {
    private var container: ModelContainer?

    override func setUp() {
        super.setUp()
        MerchantRuleProposalStore.clear()
    }

    override func tearDown() {
        MerchantRuleProposalStore.clear()
        container = nil
        super.tearDown()
    }

    private func proposal(key: String, categoryID: UUID, bookID: UUID) -> StoredRuleProposal {
        StoredRuleProposal(
            key: key, categoryID: categoryID, bookID: bookID,
            hits: 5, precision: 1.0, thinking: ["命中 5 次"], status: .pending
        )
    }

    func testProposalStoreKeepsDecidedEntriesAndReplacesPending() {
        let bookID = UUID()
        let good = UUID()
        let bad = UUID()
        let first = MerchantRuleProposalStore.replacePending(
            with: [MerchantRuleSandbox.Candidate(key: "星巴克", categoryID: good, hits: 5, distinctMerchants: 2, precision: 1.0, thinking: [])],
            bookID: bookID
        )
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].status, .pending)

        _ = MerchantRuleProposalStore.decide(key: "星巴克", bookID: bookID, status: .rejected)
        let second = MerchantRuleProposalStore.replacePending(
            with: [MerchantRuleSandbox.Candidate(key: "星巴克", categoryID: good, hits: 6, distinctMerchants: 2, precision: 1.0, thinking: [])],
            bookID: bookID
        )
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(second[0].status, .rejected, "已拒绝的提案不应重新 pending 轰炸")
        XCTAssertNotEqual(second[0].categoryID, bad)
    }

    @MainActor
    func testReclassifierOnlyTouchesAutoUnconfirmedOcrTxns() {
        let bookID = UUID()
        let account = Account(bookId: bookID, name: "测试卡", type: .debit)
        let target = UUID()
        let other = UUID()

        let auto = Txn(bookId: bookID, type: .expense, amountMinor: 2000, accountId: account.id, categoryId: other)
        auto.source = .ocr
        auto.payee = "星巴克咖啡"
        let manual = Txn(bookId: bookID, type: .expense, amountMinor: 2000, accountId: account.id, categoryId: other)
        manual.payee = "星巴克咖啡"
        let edited = Txn(bookId: bookID, type: .expense, amountMinor: 2000, accountId: account.id, categoryId: other)
        edited.source = .ocr
        edited.payee = "星巴克咖啡"
        edited.updatedAt = edited.createdAt.addingTimeInterval(60)

        let ids = MerchantRuleReclassifier.plan(txns: [auto, manual, edited], ruleKey: "星巴克", categoryID: target)
        XCTAssertEqual(ids, [auto.id])
    }

    @MainActor
    func testApplyApprovedProposalWritesRuleAndRejectsWouldHurt() throws {
        let c = ModelContainerFactory.preview()
        container = c
        let ctx = c.mainContext
        let bookID = UUID()
        let account = Account(bookId: bookID, name: "测试卡", type: .debit)
        ctx.insert(account)
        let target = UUID()
        let old = UUID()

        let auto = Txn(bookId: bookID, type: .expense, amountMinor: 2000, accountId: account.id, categoryId: old)
        auto.source = .ocr; auto.payee = "星巴克咖啡"
        let confirmed = Txn(bookId: bookID, type: .expense, amountMinor: 2000, accountId: account.id, categoryId: old)
        confirmed.payee = "其他店"
        ctx.insert(auto); ctx.insert(confirmed)
        try ctx.save()

        let goodProposal = proposal(key: "星巴克", categoryID: target, bookID: bookID)
        XCTAssertTrue(CaptureWriter.applyApprovedProposal(context: ctx, proposal: goodProposal, txns: [auto, confirmed]))
        XCTAssertEqual(auto.categoryId, target)
        XCTAssertEqual(confirmed.categoryId, old, "手工确认流水不被覆盖")
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<MerchantRule>()).count, 1)

        let badProposal = proposal(key: "星巴克", categoryID: old, bookID: bookID)
        XCTAssertFalse(CaptureWriter.applyApprovedProposal(context: ctx, proposal: badProposal, txns: [auto, confirmed]), "与既有规则分类冲突时拒绝覆盖")
    }

    @MainActor
    func testWouldHurtProposalIsRejectedWithoutWritingRule() throws {
        let c = ModelContainerFactory.preview()
        container = c
        let ctx = c.mainContext
        let bookID = UUID()
        let account = Account(bookId: bookID, name: "测试卡", type: .debit)
        ctx.insert(account)
        let target = UUID(), old = UUID()

        let confirmed = Txn(bookId: bookID, type: .expense, amountMinor: 2000, accountId: account.id, categoryId: old)
        confirmed.payee = "星巴克咖啡"
        ctx.insert(confirmed)
        try ctx.save()

        let hurtful = proposal(key: "星巴克", categoryID: target, bookID: bookID)
        XCTAssertFalse(CaptureWriter.applyApprovedProposal(context: ctx, proposal: hurtful, txns: [confirmed]))
        XCTAssertEqual(confirmed.categoryId, old)
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<MerchantRule>()).count, 0)
    }
}
