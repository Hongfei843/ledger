import XCTest
import SwiftData
@testable import Ledger

/// 「两份账本的信用卡账单会不会串」的守卫测试。
///
/// 审查报告怀疑 `Statement` 没有 `bookId` 会导致跨账本串账单。核实结论：
/// 账单永远挂在 `accountId` 上，而账户本身只属于一个账本，
/// 所以只要所有查询都按 `accountId` 过滤，就不存在串账本的通路。
/// 这个文件把那句「只要」钉成断言，防止以后有人改成按时间或全表取。
final class StatementScopeTests: XCTestCase {
    private var containers: [ModelContainer] = []

    override func tearDown() {
        containers = []
        super.tearDown()
    }

    @MainActor
    private func makeContext() -> ModelContext {
        let container = ModelContainerFactory.preview()
        containers.append(container)
        return container.mainContext
    }

    @MainActor
    func testUnsettledStatementNeverLeaksAcrossAccounts() throws {
        let context = makeContext()
        let bookA = Book(name: "账本 A", isDefault: true)
        let bookB = Book(name: "账本 B", isDefault: false)
        context.insert(bookA)
        context.insert(bookB)

        let cardA = Account(bookId: bookA.id, name: "A 的信用卡", type: .creditCard)
        let cardB = Account(bookId: bookB.id, name: "B 的信用卡", type: .creditCard)
        context.insert(cardA)
        context.insert(cardB)

        let statementA = Statement(
            accountId: cardA.id,
            periodMonth: "2026-12",
            billAmountMinor: 123_400,
            minimumPaymentMinor: 12_340,
            dueDate: Date().addingTimeInterval(86_400 * 10)
        )
        let statementB = Statement(
            accountId: cardB.id,
            periodMonth: "2026-12",
            billAmountMinor: 999_900,
            minimumPaymentMinor: 99_990,
            dueDate: Date().addingTimeInterval(86_400 * 5)
        )
        context.insert(statementA)
        context.insert(statementB)
        XCTAssertTrue(PersistenceGuard.save(context, "造账单"))

        let all = try context.fetch(FetchDescriptor<Statement>())
        XCTAssertEqual(all.count, 2)

        // 把两个账本的账单混在一起传进去，按 A 的账户过滤只能拿到 A 的。
        let resolvedForA = try XCTUnwrap(
            CreditCardBillService.latestUnsettledStatement(for: cardA.id, statements: all)
        )
        XCTAssertEqual(resolvedForA.accountId, cardA.id)
        XCTAssertEqual(resolvedForA.billAmountMinor, 123_400)

        let resolvedForB = try XCTUnwrap(
            CreditCardBillService.latestUnsettledStatement(for: cardB.id, statements: all)
        )
        XCTAssertEqual(resolvedForB.accountId, cardB.id)
        XCTAssertEqual(resolvedForB.billAmountMinor, 999_900)
    }

    @MainActor
    func testStatementsAreReachableOnlyThroughTheirOwnAccount() throws {
        let context = makeContext()
        let book = Book(name: "唯一账本", isDefault: true)
        context.insert(book)
        let card = Account(bookId: book.id, name: "信用卡", type: .creditCard)
        context.insert(card)
        let statement = Statement(
            accountId: card.id,
            periodMonth: "2026-11",
            billAmountMinor: 55_000,
            minimumPaymentMinor: 5_500,
            dueDate: Date()
        )
        context.insert(statement)
        XCTAssertTrue(PersistenceGuard.save(context, "造账单"))

        let accounts = try context.fetch(FetchDescriptor<Account>())
        let statements = try context.fetch(FetchDescriptor<Statement>())
        // 账本过滤走账户：当前账本的账户集合里不含别的账本的卡，账单自然也不会出现。
        let accountsInBook = accounts.filter { $0.bookId == book.id }
        let visible = statements.filter { statement in
            accountsInBook.contains { $0.id == statement.accountId }
        }
        XCTAssertEqual(visible.count, 1)
    }
}
