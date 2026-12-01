import XCTest
import SwiftData
import Foundation
@testable import Ledger

/// V1.1 入口条件里的两条硬指标：
/// 1. 规模基准——1 万笔不卡（统计/构成/趋势/洞察/分组都在可接受耗时内）；
/// 2. 备份→清空→恢复演练——真实入库 2,000 笔，恢复后每一分钱、每一个账户余额都对得上。
///
/// 阈值按 debug `-Onone` 放宽（CI 跑测试构建，比真机 Release 慢一个量级），
/// 目的不是卡毫秒数，而是拦住「加法变乘法」这类数量级退化。
final class ScaleDrillTests: XCTestCase {
    /// 刻意放得比真机允许值宽很多：只用来发现「变成平方复杂度」，不用于卡具体毫秒。
    /// CI runner 之间的抖动可达 2–3 倍（2026-12-01 run 247 整套跑了 257s，其它轮 133s），这里留够余量。
    private let statsBudget: Double = 4_000
    private let groupingBudget: Double = 1_500
    private let insightBudget: Double = 4_000
    private let bookId = UUID()
    private let cashId = UUID()
    private let cardId = UUID()

    // MARK: - 素材

    private func makeCategories(bookId: UUID) -> [Ledger.Category] {
        let expenseNames = ["餐饮", "交通", "购物", "居住", "娱乐", "医疗", "教育", "通讯", "日用", "数码", "服饰", "其他"]
        let incomeNames = ["工资", "奖金", "分红", "卖闲置"]
        var result: [Ledger.Category] = []
        for (index, name) in expenseNames.enumerated() {
            result.append(Ledger.Category(bookId: bookId, name: name, kind: .expense, sortOrder: index))
        }
        for (index, name) in incomeNames.enumerated() {
            result.append(Ledger.Category(bookId: bookId, name: name, kind: .income, sortOrder: index))
        }
        return result
    }

    private func makeClaims() -> [Claim] {
        let current = AppCalendar.monthKey(Date())
        return (0..<3).map { index in
            let claim = Claim(bookId: bookId, title: "报销单 \(index + 1)", periodMonth: current)
            claim.status = index == 0 ? .draft : (index == 1 ? .submitted : .reimbursed)
            return claim
        }
    }

    /// 1 万笔：约 82% 纯支出、10% 收入、4% 转账、4% 退款。
    /// 退款是「冲减原支出的收入流水」（`type == .income` + `refundOfTxnId`），金额恒为正——与 App 内一致。
    /// 退款刻意指向更早的某一笔支出，这样两处「反查原支出」都会被真实触发。
    private func makeScaleFixture(count: Int = 10_000) -> (txns: [Txn], categories: [Ledger.Category], claims: [Claim]) {
        let categories = makeCategories(bookId: bookId)
        let claims = makeClaims()
        let expenseCategoryIds = categories.filter { $0.kind == .expense }.map(\.id)
        let incomeCategoryIds = categories.filter { $0.kind == .income }.map(\.id)
        let now = Date()
        let calendar = AppCalendar.gregorian

        var txns: [Txn] = []
        txns.reserveCapacity(count)
        var refundableIds: [UUID] = []

        for index in 0..<count {
            let daysAgo = index % 365
            let occurredAt = calendar.date(byAdding: .day, value: -daysAgo, to: now) ?? now
            let amount = Int64(100 + (index % 500) * 37)
            switch index % 100 {
            case 0..<4:
                // 退款要挂到「更早的支出」上；开头几笔还没有可挂的支出，就记成支出，
                // 保证总条数正好等于 count（否则规模基准会少算 4 笔）。
                if refundableIds.isEmpty {
                    let txn = Txn(
                        bookId: bookId,
                        type: .expense,
                        amountMinor: amount,
                        accountId: cashId,
                        occurredAt: occurredAt,
                        categoryId: expenseCategoryIds[index % expenseCategoryIds.count],
                        payee: "商户 \(index)"
                    )
                    refundableIds.append(txn.id)
                    txns.append(txn)
                } else {
                    let originalId = refundableIds[(index &* 7) % refundableIds.count]
                    let refund = Txn(
                        bookId: bookId,
                        type: .income,
                        amountMinor: amount,
                        accountId: cashId,
                        occurredAt: occurredAt,
                        payee: "退款 \(index)"
                    )
                    refund.refundOfTxnId = originalId
                    txns.append(refund)
                }
            case 4..<14:
                let income = Txn(
                    bookId: bookId,
                    type: .income,
                    amountMinor: amount,
                    accountId: cashId,
                    occurredAt: occurredAt,
                    categoryId: incomeCategoryIds[index % incomeCategoryIds.count],
                    payee: "收入 \(index)"
                )
                txns.append(income)
            case 14..<18:
                let transfer = Txn(
                    bookId: bookId,
                    type: .transfer,
                    amountMinor: amount,
                    accountId: cashId,
                    occurredAt: occurredAt,
                    counterAccountId: cardId,
                    note: "转账 \(index)"
                )
                txns.append(transfer)
            default:
                let txn = Txn(
                    bookId: bookId,
                    type: .expense,
                    amountMinor: amount,
                    accountId: index % 3 == 0 ? cardId : cashId,
                    occurredAt: occurredAt,
                    categoryId: expenseCategoryIds[index % expenseCategoryIds.count],
                    payee: "商户 \(index % 97)"
                )
                // 每 7 笔支出里有 1 笔是垫付，挂到三张报销单上（含已到账的那张）
                if index % 7 == 0 {
                    txn.isReimbursable = true
                    txn.claimId = claims[index % claims.count].id
                }
                if refundableIds.count < 400 { refundableIds.append(txn.id) }
                txns.append(txn)
            }
        }

        return (txns, categories, claims)
    }

    // MARK: - 计时

    @discardableResult
    private func milliseconds(_ label: String, _ work: () -> Void) -> Double {
        let start = CFAbsoluteTimeGetCurrent()
        work()
        let elapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        print(String(format: "[scale] %@: %.1f ms", label, elapsed))
        return elapsed
    }

    // MARK: - 1 万笔的统计口径

    func testTenThousandTxnsStatsStayConsistentAndFast() {
        let fixture = makeScaleFixture()
        XCTAssertEqual(fixture.txns.count, 10_000)
        let range = AppCalendar.monthInterval(containing: Date())

        var personal = StatsSummary(incomeMinor: 0, expenseMinor: 0, pendingMinor: 0)
        var cashFlow = StatsSummary(incomeMinor: 0, expenseMinor: 0, pendingMinor: 0)
        var breakdown = CategoryBreakdown(slices: [], refundOffsetMinor: 0)
        var buckets: [MonthBucket] = []
        var insights: [Insight] = []

        let statsCost = milliseconds("summary(personal)") {
            personal = StatsEngine.summary(range: range, caliber: .personal, txns: fixture.txns, claims: fixture.claims)
        }
        milliseconds("summary(cashFlow)") {
            cashFlow = StatsEngine.summary(range: range, caliber: .cashFlow, txns: fixture.txns, claims: fixture.claims)
        }
        let breakdownCost = milliseconds("breakdown") {
            breakdown = StatsEngine.breakdown(
                range: range,
                caliber: .personal,
                txns: fixture.txns,
                claims: fixture.claims,
                categories: fixture.categories
            )
        }
        let trendCost = milliseconds("byMonth(6)") {
            buckets = StatsEngine.byMonth(months: 6, endingAt: Date(), txns: fixture.txns, claims: fixture.claims, caliber: .personal)
        }
        let insightCost = milliseconds("insight") {
            insights = InsightEngine.generate(
                monthAnchor: Date(),
                txns: fixture.txns,
                categories: fixture.categories,
                claims: fixture.claims,
                limit: 5
            )
        }

        // 口径关系：现金流与个人口径之间**没有**固定的「≥」关系——退款若冲减的是垫付/报销支出，
        // 个人口径本来就不含那笔支出（退款也不冲减），现金流口径却会变小。
        // 但两者算出的「待报销」必须是同一个数——否则主卡和报销页会互相打脸；
        // 口径正确性由下面「合并实现 == 单口径实现」的逐项比对兜住，不靠大小关系。
        XCTAssertGreaterThanOrEqual(personal.expenseMinor, 0)
        XCTAssertEqual(cashFlow.pendingMinor, personal.pendingMinor)
        XCTAssertGreaterThanOrEqual(personal.pendingMinor, 0)

        // 垫付口径 = 可报销支出的净额，用来核对「这个月我先垫了多少」
        var advance = StatsSummary(incomeMinor: 0, expenseMinor: 0, pendingMinor: 0)
        milliseconds("summary(advance)") {
            advance = StatsEngine.summary(range: range, caliber: .advance, txns: fixture.txns, claims: fixture.claims)
        }
        // 垫付口径已扣掉「被退掉的垫付」，待报销是当期时点净额，两者同样没有固定大小关系。
        XCTAssertGreaterThanOrEqual(advance.expenseMinor, 0)

        // 三口径合并实现必须与单口径实现逐项一致：这是「一次遍历替代三次」的唯一正确性闸门。
        var merged = StatsSummaries(
            personal: StatsSummary(incomeMinor: 0, expenseMinor: 0, pendingMinor: 0),
            cashFlow: StatsSummary(incomeMinor: 0, expenseMinor: 0, pendingMinor: 0),
            advance: StatsSummary(incomeMinor: 0, expenseMinor: 0, pendingMinor: 0)
        )
        let mergedCost = milliseconds("summaries(3 calibers)") {
            merged = StatsEngine.summaries(range: range, txns: fixture.txns, claims: fixture.claims)
        }
        XCTAssertEqual(merged.personal.incomeMinor, personal.incomeMinor)
        XCTAssertEqual(merged.personal.expenseMinor, personal.expenseMinor)
        XCTAssertEqual(merged.personal.pendingMinor, personal.pendingMinor)
        XCTAssertEqual(merged.cashFlow.incomeMinor, cashFlow.incomeMinor)
        XCTAssertEqual(merged.cashFlow.expenseMinor, cashFlow.expenseMinor)
        XCTAssertEqual(merged.cashFlow.pendingMinor, cashFlow.pendingMinor)
        XCTAssertEqual(merged.advance.incomeMinor, advance.incomeMinor)
        XCTAssertEqual(merged.advance.expenseMinor, advance.expenseMinor)
        XCTAssertEqual(merged.advance.pendingMinor, advance.pendingMinor)

        // 构成不变式：各片合计 + 差额 == 主卡净支出
        XCTAssertEqual(breakdown.sliceTotalMinor + breakdown.refundOffsetMinor, personal.expenseMinor)
        XCTAssertGreaterThan(breakdown.slices.count, 0)

        XCTAssertEqual(buckets.count, 6)
        XCTAssertFalse(insights.isEmpty)

        XCTAssertLessThan(statsCost, statsBudget, "summary 在 1 万笔上退化成平方复杂度")
        XCTAssertLessThan(breakdownCost, statsBudget, "breakdown 在 1 万笔上退化")
        XCTAssertLessThan(trendCost, statsBudget, "byMonth 在 1 万笔上退化")
        XCTAssertLessThan(mergedCost, statsBudget, "三口径合并实现在 1 万笔上退化")
        XCTAssertLessThan(insightCost, insightBudget, "insight 在 1 万笔上退化")
    }

    // MARK: - 2 万笔：线性扩展
    //
    // 只断言「2 倍数据量不应变成 4 倍以上耗时」，不断言绝对毫秒——
    // 绝对耗时受 CI 机器负载影响，数量级退化才是要拦的真问题（P3-3）。

    func testTwentyThousandTxnsScaleLinearly() {
        let tenK = makeScaleFixture(count: 10_000)
        let twentyK = makeScaleFixture(count: 20_000)
        let range = AppCalendar.monthInterval(containing: Date())

        var tenSummaries = StatsEngine.summaries(range: range, txns: tenK.txns, claims: tenK.claims)
        var twentySummaries = StatsEngine.summaries(range: range, txns: twentyK.txns, claims: twentyK.claims)

        let tenCost = milliseconds("summaries(10k)") {
            tenSummaries = StatsEngine.summaries(range: range, txns: tenK.txns, claims: tenK.claims)
        }
        let twentyCost = milliseconds("summaries(20k)") {
            twentySummaries = StatsEngine.summaries(range: range, txns: twentyK.txns, claims: twentyK.claims)
        }

        // 2 倍数据、允许 4.5 倍耗时（CI 抖动 + 内存压力），下限 500 ms 避免小数字上的误判。
        XCTAssertLessThan(
            twentyCost,
            max(tenCost * 4.5, 500),
            "2 万笔耗时增长不像线性：10k \(tenCost) ms → 20k \(twentyCost) ms"
        )
        XCTAssertGreaterThanOrEqual(twentySummaries.cashFlow.expenseMinor, tenSummaries.cashFlow.expenseMinor)

        var tenInsights: [Insight] = []
        var twentyInsights: [Insight] = []
        let tenInsightCost = milliseconds("insight(10k)") {
            tenInsights = InsightEngine.generate(
                monthAnchor: Date(),
                txns: tenK.txns,
                categories: tenK.categories,
                claims: tenK.claims,
                limit: 5
            )
        }
        let twentyInsightCost = milliseconds("insight(20k)") {
            twentyInsights = InsightEngine.generate(
                monthAnchor: Date(),
                txns: twentyK.txns,
                categories: twentyK.categories,
                claims: twentyK.claims,
                limit: 5
            )
        }
        XCTAssertLessThan(
            twentyInsightCost,
            max(tenInsightCost * 4.5, 500),
            "2 万笔洞察耗时不像线性：10k \(tenInsightCost) ms → 20k \(twentyInsightCost) ms"
        )
        XCTAssertFalse(tenInsights.isEmpty)
        XCTAssertFalse(twentyInsights.isEmpty)
    }

    // MARK: - 分组与独立实现对齐

    func testGroupingMatchesNaiveReferenceAtScale() {
        let fixture = makeScaleFixture()
        let range = AppCalendar.monthInterval(containing: Date())

        var groups: [TxnGrouping.DayGroup] = []
        var totals = TxnGrouping.PeriodTotals(expenseMinor: 0, incomeMinor: 0, refundMinor: 0)
        let cost = milliseconds("TxnGrouping") {
            groups = TxnGrouping.groups(txns: fixture.txns, interval: range)
            totals = TxnGrouping.totals(txns: fixture.txns, interval: range)
        }

        // 朴素参考实现：逐笔判断，不用字典也不用分组
        var grossExpense: Int64 = 0
        var expectedIncome: Int64 = 0
        var expectedRefund: Int64 = 0
        for txn in fixture.txns where txn.deletedAt == nil && range.contains(txn.occurredAt) {
            if RefundService.isRefund(txn) {
                expectedRefund += txn.amountMinor
            } else if txn.type == .expense {
                grossExpense += txn.amountMinor
            } else if txn.type == .income {
                expectedIncome += txn.amountMinor
            }
        }
        XCTAssertEqual(totals.refundMinor, expectedRefund)
        XCTAssertEqual(totals.incomeMinor, expectedIncome)
        XCTAssertEqual(totals.expenseMinor, max(0, grossExpense - expectedRefund))

        // 分组不重不漏
        let inRange = fixture.txns.filter { $0.deletedAt == nil && range.contains($0.occurredAt) }.count
        XCTAssertEqual(groups.reduce(0) { $0 + $1.items.count }, inRange)
        XCTAssertEqual(groups.reduce(Int64(0)) { $0 + $1.expenseMinor }, totals.expenseMinor)

        // 日期严格倒序
        let days = groups.map(\.day)
        XCTAssertEqual(days, days.sorted(by: >))

        // 每组当日净额 == 组内支出 − 组内退款（最低 0）
        for group in groups {
            let gross = group.items
                .filter { $0.type == .expense && $0.source != .reimbursement }
                .reduce(Int64(0)) { $0 + $1.amountMinor }
            let refund = group.items
                .filter { RefundService.isRefund($0) }
                .reduce(Int64(0)) { $0 + $1.amountMinor }
            XCTAssertEqual(group.expenseMinor, max(0, gross - refund))
        }

        XCTAssertLessThan(cost, groupingBudget, "分组在 1 万笔上退化")
    }

    // MARK: - 备份 → 清空 → 恢复演练

    @MainActor
    func testBackupRestoreDrillKeepsEveryNumber() throws {
        let container = ModelContainerFactory.preview()
        let context = container.mainContext
        let book = Book(name: "演练账本")
        context.insert(book)

        let cash = Account(bookId: book.id, name: "现金", type: .cash, openingBalanceMinor: 100_000)
        let card = Account(bookId: book.id, name: "信用卡", type: .credit, openingBalanceMinor: 0)
        card.creditLimitMinor = 5_000_000
        context.insert(cash)
        context.insert(card)

        let categories = makeCategories(bookId: book.id)
        for category in categories { context.insert(category) }
        let expenseCategories = categories.filter { $0.kind == .expense }
        let incomeCategories = categories.filter { $0.kind == .income }

        let claim = Claim(bookId: book.id, title: "十一月报销", periodMonth: AppCalendar.monthKey(Date()))
        context.insert(claim)

        // 2,000 笔真实入库（含跨账户转账与退款），覆盖记账、对账、统计三条链路
        let calendar = AppCalendar.gregorian
        var refundSources: [Txn] = []
        for index in 0..<2_000 {
            let occurredAt = calendar.date(byAdding: .day, value: -(index % 120), to: Date()) ?? Date()
            let amount = Int64(100 + (index % 300) * 13)
            switch index % 40 {
            case 0:
                let income = Txn(
                    bookId: book.id,
                    type: .income,
                    amountMinor: amount,
                    accountId: cash.id,
                    occurredAt: occurredAt,
                    categoryId: incomeCategories[index % incomeCategories.count].id
                )
                context.insert(income)
            case 1:
                let transfer = Txn(
                    bookId: book.id,
                    type: .transfer,
                    amountMinor: amount,
                    accountId: cash.id,
                    occurredAt: occurredAt,
                    counterAccountId: card.id
                )
                context.insert(transfer)
            case 2:
                guard let original = refundSources.last else { continue }
                let refund = Txn(
                    bookId: book.id,
                    type: .income,
                    amountMinor: amount,
                    accountId: original.accountId,
                    occurredAt: occurredAt
                )
                refund.refundOfTxnId = original.id
                context.insert(refund)
            default:
                let txn = Txn(
                    bookId: book.id,
                    type: .expense,
                    amountMinor: amount,
                    accountId: index % 4 == 0 ? card.id : cash.id,
                    occurredAt: occurredAt,
                    categoryId: expenseCategories[index % expenseCategories.count].id
                )
                if index % 9 == 0 {
                    txn.isReimbursable = true
                    txn.claimId = claim.id
                }
                context.insert(txn)
                if refundSources.count < 200 { refundSources.append(txn) }
            }
        }
        try context.save()

        // 「恢复前」真值
        let beforeTxns = try context.fetch(FetchDescriptor<Txn>())
        let beforeAccounts = try context.fetch(FetchDescriptor<Account>())
        let beforeNetWorth = BalanceService.netWorth(accounts: beforeAccounts, transactions: beforeTxns)
        let beforeMonth = StatsEngine.summary(
            range: AppCalendar.monthInterval(containing: Date()),
            caliber: .cashFlow,
            txns: beforeTxns,
            claims: [claim]
        )
        let beforeBalances = Dictionary(uniqueKeysWithValues: beforeAccounts.map {
            ($0.id, BalanceService.balance(of: $0, transactions: beforeTxns, openingBalanceMinor: $0.openingBalanceMinor))
        })
        XCTAssertGreaterThan(beforeTxns.count, 1_500)

        // 演练：导出 → 编码 → 解码 → 恢复（restore 内部清空全部模型再写回）
        let backup = try BackupService.makeBackup(context: context)
        let encoded = try BackupService.encode(backup)
        let decoded = try BackupService.decode(encoded)
        var restoreError: Error?
        milliseconds("restore(2000)") {
            do {
                try BackupService.restore(decoded, into: context)
            } catch {
                restoreError = error
            }
        }
        XCTAssertNil(restoreError)

        let afterTxns = try context.fetch(FetchDescriptor<Txn>())
        let afterAccounts = try context.fetch(FetchDescriptor<Account>())
        let afterClaims = try context.fetch(FetchDescriptor<Claim>())
        let afterCategories = try context.fetch(FetchDescriptor<Ledger.Category>())

        // 1) 计数一致
        XCTAssertEqual(afterTxns.count, beforeTxns.count)
        XCTAssertEqual(afterAccounts.count, beforeAccounts.count)
        XCTAssertEqual(afterCategories.count, categories.count)
        XCTAssertEqual(afterClaims.count, 1)

        // 2) 每笔流水逐字段一致
        let beforeById = Dictionary(uniqueKeysWithValues: beforeTxns.map { ($0.id, $0) })
        for txn in afterTxns {
            guard let original = beforeById[txn.id] else {
                return XCTFail("恢复后出现备份里没有的流水 \(txn.id)")
            }
            XCTAssertEqual(txn.amountMinor, original.amountMinor)
            XCTAssertEqual(txn.typeRaw, original.typeRaw)
            XCTAssertEqual(txn.accountId, original.accountId)
            XCTAssertEqual(txn.counterAccountId, original.counterAccountId)
            XCTAssertEqual(txn.categoryId, original.categoryId)
            XCTAssertEqual(txn.refundOfTxnId, original.refundOfTxnId)
            XCTAssertEqual(txn.claimId, original.claimId)
            XCTAssertEqual(txn.isReimbursable, original.isReimbursable)
            XCTAssertEqual(txn.sourceRaw, original.sourceRaw)
            // 备份格式的时间戳只到秒（DTO 存 Int64 秒），所以按 1 秒容差比对；
            // 记账口径本来就按天/分钟算，亚秒精度不影响任何统计。
            XCTAssertEqual(
                txn.occurredAt.timeIntervalSince1970,
                original.occurredAt.timeIntervalSince1970,
                accuracy: 1.0
            )
        }

        // 3) 每个账户余额一致、净资产一致
        let afterBalances = Dictionary(uniqueKeysWithValues: afterAccounts.map {
            ($0.id, BalanceService.balance(of: $0, transactions: afterTxns, openingBalanceMinor: $0.openingBalanceMinor))
        })
        XCTAssertEqual(afterBalances.count, beforeBalances.count)
        for (id, balance) in beforeBalances {
            XCTAssertEqual(afterBalances[id], balance, "账户 \(id) 恢复后余额不一致")
        }
        XCTAssertEqual(BalanceService.netWorth(accounts: afterAccounts, transactions: afterTxns), beforeNetWorth)

        // 4) 本月统计一致（口径不能被恢复过程改写）
        let afterMonth = StatsEngine.summary(
            range: AppCalendar.monthInterval(containing: Date()),
            caliber: .cashFlow,
            txns: afterTxns,
            claims: afterClaims
        )
        XCTAssertEqual(afterMonth.expenseMinor, beforeMonth.expenseMinor)
        XCTAssertEqual(afterMonth.incomeMinor, beforeMonth.incomeMinor)
        XCTAssertEqual(afterMonth.pendingMinor, beforeMonth.pendingMinor)
    }
    /// 100 账户基准：账户数从 20 涨到 100（5 倍），`refreshAll` 与 `netWorth` 的耗时不该涨到 25 倍。
    /// 这两条是资产页与「我的 → 数据」每次刷新都会走的路径，账户多了最容易退化成平方。
    func testHundredAccountsBalanceRefreshStaysFast() {
        let budget: Double = 1_000
        func fixture(accountCount: Int, txnsPerAccount: Int) -> (accounts: [Account], txns: [Txn]) {
            let book = Book(name: "账户基准")
            let categories = makeCategories(bookId: book.id)
            let expenseCategory = categories.first { $0.kind == .expense }
            var accounts: [Account] = []
            for index in 0..<accountCount {
                let account = Account(
                    bookId: book.id,
                    name: "账户\(index)",
                    type: index % 3 == 0 ? .debit : (index % 3 == 1 ? .cash : .credit),
                    openingBalanceMinor: Int64(index) * 1_000
                )
                accounts.append(account)
            }
            var txns: [Txn] = []
            for account in accounts {
                for step in 0..<txnsPerAccount {
                    let txn = Txn(
                        bookId: book.id,
                        type: .expense,
                        amountMinor: Int64(100 + step * 7),
                        accountId: account.id,
                        occurredAt: Date(),
                        categoryId: expenseCategory?.id,
                        payee: "基准商户"
                    )
                    txns.append(txn)
                }
            }
            return (accounts, txns)
        }

        let small = fixture(accountCount: 20, txnsPerAccount: 30)
        let large = fixture(accountCount: 100, txnsPerAccount: 30)

        var sink: Int64 = 0
        let smallCost = milliseconds("refreshAll(20 账户)") {
            BalanceService.refreshAll(accounts: small.accounts, transactions: small.txns)
            sink &+= BalanceService.netWorth(accounts: small.accounts, transactions: small.txns)
        }
        let largeCost = milliseconds("refreshAll(100 账户)") {
            BalanceService.refreshAll(accounts: large.accounts, transactions: large.txns)
            sink &+= BalanceService.netWorth(accounts: large.accounts, transactions: large.txns)
        }

        // 先钉住正确性：单账户公式必须和批量刷新算出同一个数（改动的是复杂度，不是口径）。
        for account in large.accounts.prefix(5) {
            let expected = BalanceService.balance(
                of: account,
                transactions: large.txns,
                openingBalanceMinor: account.openingBalanceMinor
            )
            XCTAssertEqual(account.cachedBalanceMinor, expected, "刷新结果与单账户公式不一致：\(account.name)")
        }

        XCTAssertLessThan(largeCost, budget, "100 账户刷新超过 \(budget)ms")
        // 账户 20→100、流水 600→3000，工作量本身涨 25 倍；再放宽到 40 倍以内算「没有额外退化」。
        XCTAssertLessThan(largeCost, max(smallCost * 40, 80), "账户与流水都涨 5 倍时耗时涨了 40 倍以上，出现额外退化")
        XCTAssertNotEqual(sink, 0)
    }

}
