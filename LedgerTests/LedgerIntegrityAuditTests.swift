import XCTest
@testable import Ledger

/// 全库结构完整性审计：只报告不修复；覆盖重复 ID、悬空引用、负金额、孤儿账本与聚合溢出。
final class LedgerIntegrityAuditTests: XCTestCase {
    private func makeCleanInput() -> (LedgerIntegrityAudit.Input, Book, Account, Ledger.Category, Claim) {
        let book = Book()
        let account = Account(bookId: book.id, name: "测试卡", type: .debit)
        let category = Ledger.Category(bookId: book.id, name: "餐饮", kind: .expense)
        let claim = Claim(bookId: book.id, title: "差旅", periodMonth: "2026-12")
        let txn = Txn(bookId: book.id, type: .expense, amountMinor: 3800, accountId: account.id, categoryId: category.id)
        txn.claimId = claim.id
        return (
            LedgerIntegrityAudit.Input(
                txns: [txn], accounts: [account], categories: [category], claims: [claim], books: [book]
            ),
            book, account, category, claim
        )
    }

    func testCleanSnapshotHasNoFindings() {
        let (input, _, _, _, _) = makeCleanInput()
        let report = LedgerIntegrityAudit.audit(input)
        XCTAssertTrue(report.isClean)
        XCTAssertEqual(report.txnCount, 1)
        XCTAssertEqual(report.accountCount, 1)
        XCTAssertEqual(report.errorCount, 0)
    }

    func testDuplicateIDsAndNonPositiveAmountsAreReported() {
        let (input, book, account, _, _) = makeCleanInput()
        let txn = input.txns[0]
        let duplicate = Txn(bookId: book.id, type: .expense, amountMinor: 0, accountId: account.id)
        duplicate.id = txn.id
        let bad = Txn(bookId: book.id, type: .expense, amountMinor: -100, accountId: account.id)
        bad.typeRaw = "unknown"

        let report = LedgerIntegrityAudit.audit(
            LedgerIntegrityAudit.Input(txns: [txn, duplicate, bad], accounts: [account], books: [book])
        )
        XCTAssertTrue(report.findings.contains { $0.code == "DUPLICATE_ID" && $0.entity == "Txn" })
        XCTAssertTrue(report.findings.contains { $0.code == "NON_POSITIVE_AMOUNT" })
        XCTAssertTrue(report.findings.contains { $0.code == "INVALID_TXN_TYPE" })
        XCTAssertGreaterThan(report.errorCount, 0)
    }

    func testDanglingReferencesAndOrphanBookAreReportedWithoutAutoFix() {
        let (input, book, account, _, claim) = makeCleanInput()
        let txn = input.txns[0]
        txn.accountId = UUID()
        txn.counterAccountId = UUID()
        txn.categoryId = UUID()
        txn.claimId = UUID()
        txn.loanId = UUID()
        txn.bookId = UUID()

        let loan = Loan(
            bookId: book.id, name: "测试贷款", type: .other, principalMinor: 100_000,
            annualRateBp: 0, termMonths: 1, startDate: Date(), firstDueDate: Date(),
            dueDay: 1, repaymentMethod: .equalInstallment, paymentAccountId: account.id
        )
        let inputWithLoan = LedgerIntegrityAudit.Input(
            txns: input.txns, accounts: input.accounts, categories: input.categories,
            claims: input.claims, loans: [loan], books: input.books
        )
        let report = LedgerIntegrityAudit.audit(inputWithLoan)
        let codes = Set(report.findings.map(\.code))
        XCTAssertTrue(codes.contains("DANGLING_ACCOUNT"))
        XCTAssertTrue(codes.contains("DANGLING_COUNTER_ACCOUNT"))
        XCTAssertTrue(codes.contains("DANGLING_CATEGORY"))
        XCTAssertTrue(codes.contains("DANGLING_CLAIM"))
        XCTAssertTrue(codes.contains("DANGLING_LOAN"))
        XCTAssertTrue(codes.contains("ORPHAN_BOOK"))
        // 审计纯报告：不改输入对象
        XCTAssertNotEqual(txn.accountId, account.id)
        XCTAssertEqual(input.claims[0].id, claim.id)
        XCTAssertEqual(report.accountCount, 1)
    }

    func testSoftDeletedEntitiesAreIgnoredAndAggregateOverflowIsWarning() {
        let (input, book, account, _, _) = makeCleanInput()
        let deleted = Txn(bookId: book.id, type: .expense, amountMinor: -1, accountId: UUID())
        deleted.deletedAt = Date()
        let hugeA = Txn(bookId: book.id, type: .expense, amountMinor: Int64.max, accountId: account.id)
        let hugeB = Txn(bookId: book.id, type: .expense, amountMinor: Int64.max, accountId: account.id)

        let report = LedgerIntegrityAudit.audit(
            LedgerIntegrityAudit.Input(txns: [input.txns[0], deleted, hugeA, hugeB], accounts: [account], books: [book])
        )
        XCTAssertFalse(report.findings.contains { $0.code == "NON_POSITIVE_AMOUNT" })
        XCTAssertFalse(report.findings.contains { $0.code == "DANGLING_ACCOUNT" })
        let overflow = report.findings.first { $0.code == "AGGREGATE_OVERFLOW" }
        XCTAssertNotNil(overflow)
        XCTAssertEqual(overflow?.severity, .warning)
        XCTAssertEqual(report.errorCount, 0)
    }
}
