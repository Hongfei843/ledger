import XCTest
import SwiftUI
import Foundation
@testable import Ledger

/// L-B 记一笔 2.0（M2-B）字段映射、固定分类顺序、源码契约与守门测试。测试数据全虚构。
final class EntryLBM2Tests: XCTestCase {

    private func checkoutRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent() // LedgerTests
        url.deleteLastPathComponent() // repo root
        return url
    }

    private func readSource(_ relative: String) -> String {
        let url = checkoutRoot().appendingPathComponent(relative)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    // MARK: - QuickFillPlan 纯函数映射

    func testQuickFillMapsExpenseAmountPayeeCategoryAccountAndDate() {
        let cat = UUID()
        let acc = UUID()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let input = EntryQuickFillInput(
            amountMinor: 3250,
            typeRaw: "expense",
            payee: "测试面馆",
            note: "加班餐",
            occurredAt: date,
            categoryId: cat,
            accountId: acc
        )
        let patch = EntryQuickFillPlan.makePatch(
            input: input,
            candidateCategories: [EntryQuickFillCandidate(id: cat, name: "餐饮")],
            candidateAccounts: [EntryQuickFillCandidate(id: acc, name: "现金")]
        )
        XCTAssertEqual(patch.type, .expense)
        XCTAssertEqual(patch.amountMinor, 3250)
        XCTAssertEqual(patch.payee, "测试面馆")
        XCTAssertEqual(patch.note, "加班餐")
        XCTAssertEqual(patch.occurredAt, date)
        XCTAssertEqual(patch.categoryId, cat)
        XCTAssertEqual(patch.accountId, acc)
        XCTAssertEqual(patch.hint, "已填入，请核对")
    }

    func testQuickFillMapsIncomeAndRefundDirection() {
        let income = EntryQuickFillPlan.makePatch(
            input: EntryQuickFillInput(amountMinor: 800000, typeRaw: "income"),
            candidateCategories: [],
            candidateAccounts: []
        )
        XCTAssertEqual(income.type, .income)
        XCTAssertEqual(income.amountMinor, 800000)

        let refund = EntryQuickFillPlan.makePatch(
            input: EntryQuickFillInput(amountMinor: 2000, typeRaw: "income", isRefund: true),
            candidateCategories: [],
            candidateAccounts: []
        )
        XCTAssertEqual(refund.type, .income)
        XCTAssertEqual(refund.amountMinor, 2000)
    }

    func testQuickFillRejectsNonPositiveOrNilAmount() {
        for bad in [Int64?(0), Int64?(-500), Int64?.none] {
            let patch = EntryQuickFillPlan.makePatch(
                input: EntryQuickFillInput(amountMinor: bad, typeRaw: "expense"),
                candidateCategories: [],
                candidateAccounts: []
            )
            XCTAssertNil(patch.amountMinor)
            XCTAssertTrue(patch.hint.contains("金额"))
        }
    }

    func testQuickFillRejectsCrossBookOrStaleIds() {
        let currentCat = UUID()
        let currentAcc = UUID()
        let otherBookCat = UUID()
        let otherBookAcc = UUID()
        let patch = EntryQuickFillPlan.makePatch(
            input: EntryQuickFillInput(
                amountMinor: 1000,
                typeRaw: "expense",
                categoryId: otherBookCat,
                accountId: otherBookAcc
            ),
            candidateCategories: [EntryQuickFillCandidate(id: currentCat, name: "餐饮")],
            candidateAccounts: [EntryQuickFillCandidate(id: currentAcc, name: "储蓄卡")]
        )
        XCTAssertNil(patch.categoryId)
        XCTAssertNil(patch.accountId)
    }

    func testQuickFillFallsBackToNameHintsWithinCandidates() {
        let trafficId = UUID()
        let bankId = UUID()
        let patch = EntryQuickFillPlan.makePatch(
            input: EntryQuickFillInput(
                amountMinor: 2600,
                typeRaw: "expense",
                categoryId: UUID(), // 不在候选内则尝试名称提示
                categoryNameHint: "交通",
                accountNameHint: "测试银行储蓄卡"
            ),
            candidateCategories: [
                EntryQuickFillCandidate(id: UUID(), name: "餐饮"),
                EntryQuickFillCandidate(id: trafficId, name: "交通")
            ],
            candidateAccounts: [EntryQuickFillCandidate(id: bankId, name: "测试银行储蓄卡")]
        )
        XCTAssertEqual(patch.categoryId, trafficId)
        XCTAssertEqual(patch.accountId, bankId)
    }

    func testQuickFillTransferClearsCategoryAndKeepsAccounts() {
        let fromAcc = UUID()
        let patch = EntryQuickFillPlan.makePatch(
            input: EntryQuickFillInput(amountMinor: 50000, typeRaw: "transfer", categoryId: UUID(), accountId: fromAcc),
            candidateCategories: [EntryQuickFillCandidate(id: UUID(), name: "餐饮")],
            candidateAccounts: [EntryQuickFillCandidate(id: fromAcc, name: "储蓄卡")]
        )
        XCTAssertEqual(patch.type, .transfer)
        XCTAssertNil(patch.categoryId)
        XCTAssertEqual(patch.accountId, fromAcc)
    }

    func testQuickFillUnknownTypesNormalizeToExpense() {
        for raw in ["adjustment", "loanPayment", "unknown", ""] {
            XCTAssertEqual(EntryQuickFillPlan.resolvedType(for: raw), .expense, "raw=\(raw)")
        }
        XCTAssertEqual(EntryQuickFillPlan.resolvedType(for: "income"), .income)
        XCTAssertEqual(EntryQuickFillPlan.resolvedType(for: "transfer"), .transfer)
    }

    func testQuickFillEmptyPayeeNoteBecomeNil() {
        let patch = EntryQuickFillPlan.makePatch(
            input: EntryQuickFillInput(amountMinor: 1000, typeRaw: "expense", payee: "   ", note: "  \n "),
            candidateCategories: [],
            candidateAccounts: []
        )
        XCTAssertNil(patch.payee)
        XCTAssertNil(patch.note)
    }

    func testQuickFillInputFromCaptureDraft() {
        let cat = UUID()
        let acc = UUID()
        let date = Date(timeIntervalSince1970: 1_800_100_000)
        let draft = CaptureDraft(
            amountMinor: 4200,
            type: .expense,
            payee: "测试咖啡",
            occurredAt: date,
            categoryId: cat,
            accountId: acc,
            note: "热美式",
            source: .voice,
            isRefund: false
        )
        let input = EntryQuickFillInput(draft: draft)
        XCTAssertEqual(input.amountMinor, 4200)
        XCTAssertEqual(input.typeRaw, "expense")
        XCTAssertEqual(input.payee, "测试咖啡")
        XCTAssertEqual(input.note, "热美式")
        XCTAssertEqual(input.occurredAt, date)
        XCTAssertEqual(input.categoryId, cat)
        XCTAssertEqual(input.accountId, acc)
    }

    @MainActor
    func testUnifiedQuickFillParserEntryIntegration() {
        let bookId = UUID()
        let meal = Category(bookId: bookId, name: "餐饮", kind: .expense)
        let salary = Category(bookId: bookId, name: "工资", kind: .income)
        let cash = Account(bookId: bookId, name: "现金", type: .cash)
        let catalog = CaptureCatalog.make(
            categories: [meal, salary],
            accounts: [cash],
            rules: [],
            bookId: bookId
        )
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expenseInput = EntrySheet.parseQuickFillInput("昨天午饭 32.5 块", catalog: catalog, now: now)
        XCTAssertEqual(expenseInput.amountMinor, 3250)
        XCTAssertEqual(expenseInput.typeRaw, "expense")

        let patch = EntryQuickFillPlan.makePatch(
            input: expenseInput,
            candidateCategories: [EntryQuickFillCandidate(id: meal.id, name: meal.name)],
            candidateAccounts: [EntryQuickFillCandidate(id: cash.id, name: cash.name)]
        )
        XCTAssertEqual(patch.amountMinor, 3250)
        XCTAssertEqual(patch.categoryId, meal.id)
        XCTAssertEqual(patch.accountId, cash.id)
        XCTAssertNotNil(patch.occurredAt)

        let incomeInput = EntrySheet.parseQuickFillInput("工资到账 8000", catalog: catalog, now: now)
        XCTAssertEqual(incomeInput.typeRaw, "income")
        XCTAssertEqual(incomeInput.amountMinor, 800000)
    }

    // MARK: - 分类固定顺序与可见性（纯函数）

    func testVisibleCategoriesUseFixedSortOrderAndFilterSpecialKinds() {
        let bookId = UUID()
        let otherBook = UUID()
        func makeCat(_ name: String, _ order: Int, kind: Ledger.CategoryKind = .expense, book: UUID? = nil) -> Ledger.Category {
            Ledger.Category(bookId: book ?? bookId, name: name, kind: kind, sortOrder: order)
        }
        let transport = makeCat("交通", 40)
        let food = makeCat("餐饮", 10)
        let other = makeCat("其他", 60)
        let shopping = makeCat("购物", 20)
        let reimburse = makeCat("报销", 15)
        let transfer = makeCat("转账", 30)
        let archived = makeCat("服饰", 5)
        archived.isArchived = true
        let deleted = makeCat("娱乐", 6)
        deleted.deletedAt = Date()
        let income = makeCat("工资", 1, kind: .income)
        let crossBook = makeCat("餐饮", 2, book: otherBook)

        let all = [transport, other, reimburse, shopping, transfer, archived, deleted, income, crossBook, food]
        let visible = EntrySheet.visibleCategories(
            from: all,
            kind: .expense,
            rawBook: bookId.uuidString,
            selectedCategoryId: nil
        )
        XCTAssertEqual(visible.map(\.id), [food.id, shopping.id, transport.id, other.id])

        let editingLegacyReimburse = EntrySheet.visibleCategories(
            from: all,
            kind: .expense,
            rawBook: bookId.uuidString,
            selectedCategoryId: reimburse.id
        )
        XCTAssertEqual(editingLegacyReimburse.map(\.id), [food.id, reimburse.id, shopping.id, transport.id, other.id])
    }

    // MARK: - UI smoke #2 场景模拟（打开→未输入→取消秒关）

    func testSmokeOpenAndImmediateCancelSnapshotIsClean() {
        let bookCategory = UUID()
        let lastAccount = UUID()
        let openDate = Date(timeIntervalSince1970: 1_800_000_000)
        // prepareDefaults 自动填入上次账户和默认分类后的基线
        let baseline = EntryFormSnapshot(
            type: .expense,
            amountMinor: 0,
            categoryId: bookCategory,
            accountId: lastAccount,
            occurredAt: openDate
        )
        XCTAssertFalse(EntryFormSnapshot.isFormDirty(current: baseline, baseline: baseline))
        // 极快点击导致 baseline 尚未捕获时的兜底规则同样不脏
        XCTAssertFalse(EntryFormSnapshot.fallbackNewFormIsDirty(amountMinor: 0, payee: "", note: ""))

        // 用户输入一位金额后变脏，需弹放弃确认
        let typed = EntryFormSnapshot(
            type: .expense,
            amountMinor: 100,
            categoryId: bookCategory,
            accountId: lastAccount,
            occurredAt: openDate
        )
        XCTAssertTrue(EntryFormSnapshot.isFormDirty(current: typed, baseline: baseline))
    }

    // MARK: - 源码契约与守门

    func testEntrySheetLBSurfaceContractsInSource() {
        let source = readSource("Ledger/Features/Entry/EntrySheet.swift")
        XCTAssertFalse(source.isEmpty)
        for needle in [
            "LedgerSegmentedControl",
            "entry.cancel",
            ".accessibilityLabel(\"取消\")",
            "再记一笔",
            "保存",
            "entry.saveAndNew",
            "＋新建",
            "报销",
            "可报销",
            "CategoryManageView",
            "EntryQuickFillSheet",
            ".interactiveDismissDisabled(isDirty)",
            "放弃本次记账",
            "继续记账",
            "applyReimbursable",
            "draftClaimId",
            "StatementSettlementService.rebuild",
            "PersistenceGuard.save",
            "refreshBalances",
            "EntryDetectedPaymentBanner",
            "prefillName:",
            "applyTemplate",
            "saveAsTemplate",
            "defaultTemplateName",
            "applyQuickFillText",
            "parseQuickFillInput",
            "UnifiedEntryParser.parseDraft(trimmed, catalog: catalog, source: .voice",
            "EntryCategoryCell("
        ] {
            XCTAssertTrue(source.contains(needle), "EntrySheet 缺少契约片段：\(needle)")
        }
    }

    func testEntrySheetGridFixedOrderAndLegacyRemovalContracts() {
        let source = readSource("Ledger/Features/Entry/EntrySheet.swift")
        XCTAssertTrue(source.contains("GridItem(.flexible()"))
        XCTAssertTrue(source.contains("CategoryGridMetrics.compactColumns"))
        XCTAssertTrue(source.contains("lhs.sortOrder < rhs.sortOrder"))
        XCTAssertTrue(source.contains("EntryK5Keypad("))

        for forbidden in [
            "GridItem(.fixed",
            "gridColumnWidth",
            "GeometryReader",
            "quickDateBar",
            "usageCache",
            "accountSwitchButton",
            "templateStrip",
            "EntryKeypad("
        ] {
            XCTAssertFalse(source.contains(forbidden), "EntrySheet 不应再包含：\(forbidden)")
        }

        // 静态方法签名保持兼容
        for signature in [
            "static func applyingSubcategory(",
            "static func removingSubcategory(",
            "static func removingKnownSubcategoryPrefixes(",
            "init(\n        editingTxn: Txn? = nil,"
        ] {
            XCTAssertTrue(source.contains(signature), "缺少兼容签名：\(signature)")
        }
    }

    func testK5KeypadAndPureFoundationFilesContracts() {
        let keypad = readSource("Ledger/Features/Entry/EntryK5Keypad.swift")
        XCTAssertFalse(keypad.isEmpty)
        for needle in [
            "HStack(alignment: .top, spacing: Self.keySpacing)",
            "CalcOp.plus",
            "CalcOp.minus",
            "CalcOp.multiply",
            "CalcOp.divide",
            "Self.keyHeight * 3 + Self.keySpacing * 2",
            ".keycapStyle()",
            ".accessibilityLabel"
        ] {
            XCTAssertTrue(keypad.contains(needle), "EntryK5Keypad 缺少：\(needle)")
        }
        XCTAssertEqual(EntryK5Keypad.keySpacing, 6)
        XCTAssertGreaterThanOrEqual(EntryK5Keypad.keyHeight, 44)

        let calcSource = readSource("Ledger/Domain/EntryCalculator.swift")
        XCTAssertTrue(calcSource.contains("import Foundation"))
        XCTAssertFalse(calcSource.contains("import SwiftUI"))
        XCTAssertFalse(calcSource.contains("import SwiftData"))

        let planSource = readSource("Ledger/Features/Entry/EntryQuickFillPlan.swift")
        XCTAssertTrue(planSource.contains("import Foundation"))
        XCTAssertFalse(planSource.contains("import SwiftUI"))
        XCTAssertFalse(planSource.contains("import SwiftData"))
    }

    func testK5KeypadVerticalOperatorColumnAndEntryLayoutOrderContracts() throws {
        let keypad = readSource("Ledger/Features/Entry/EntryK5Keypad.swift")
        let plusR = try XCTUnwrap(keypad.range(of: "operatorKey(CalcOp.plus)"))
        let minusR = try XCTUnwrap(keypad.range(of: "operatorKey(CalcOp.minus)"))
        let mulR = try XCTUnwrap(keypad.range(of: "operatorKey(CalcOp.multiply)"))
        let divR = try XCTUnwrap(keypad.range(of: "operatorKey(CalcOp.divide)"))
        XCTAssertTrue(plusR.lowerBound < minusR.lowerBound && minusR.lowerBound < mulR.lowerBound && mulR.lowerBound < divR.lowerBound, "加减乘除须从上到下竖排一列")
        XCTAssertEqual(EntryK5Keypad.equalsHeight, EntryK5Keypad.keyHeight * 3 + EntryK5Keypad.keySpacing * 2, "等号竖跨 3 行高度精确匹配 3 键 + 2 间距")

        let sheet = readSource("Ledger/Features/Entry/EntrySheet.swift")
        let catR = try XCTUnwrap(sheet.range(of: "middleRegion\n"))
        let infoR = try XCTUnwrap(sheet.range(of: "inlineInfoRow\n"))
        let amtR = try XCTUnwrap(sheet.range(of: "amountCard\n"))
        let barR = try XCTUnwrap(sheet.range(of: "bottomBar\n"))
        XCTAssertTrue(catR.lowerBound < infoR.lowerBound && infoR.lowerBound < amtR.lowerBound && amtR.lowerBound < barR.lowerBound, "分类区 → 一行 chips → 金额与账户并列卡 → 键盘 顺序契约")
    }

    func testNewAndModifiedSourcesRespectDesignGuardrails() {
        let files = [
            "Ledger/Features/Entry/EntrySheet.swift",
            "Ledger/Features/Entry/EntryK5Keypad.swift",
            "Ledger/Features/Entry/EntryQuickFillSheet.swift",
            "Ledger/Features/Entry/EntryQuickFillPlan.swift",
            "Ledger/Domain/EntryCalculator.swift"
        ]
        for path in files {
            let source = readSource(path)
            XCTAssertFalse(source.isEmpty, "文件不可为空：\(path)")
            for forbidden in [".shadow(", "glassEffect", "SectorMark", ".fileImporter(", "Divider("] {
                XCTAssertFalse(source.contains(forbidden), "\(path) 命中禁用子串：\(forbidden)")
            }
            if path.contains("/Features/") {
                let chunks = source.components(separatedBy: "cornerRadius(").dropFirst()
                for chunk in chunks {
                    let trimmed = chunk.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
                    XCTAssertNotEqual(trimmed.first?.isNumber, true, "\(path) 不得写数字散值 cornerRadius")
                }
            }
        }
    }

    func testEntryLBSectionsSourceContractsAndGuardrails() {
        let source = readSource("Ledger/Features/Entry/EntryLBSections.swift")
        XCTAssertFalse(source.isEmpty)
        for needle in [
            "CategoryIconView(category: category",
            ".contextMenu",
            "改名称",
            "改图标",
            "EntryCategoryIconSheet",
            "EntryAccountPickerSheet",
            "EntryDatePickerSheet",
            "EntryTransferAccountsSection",
            "EntryDetectedPaymentBanner",
            "LedgerHairline",
            "PersistenceGuard.save",
            "mode: .sheet"
        ] {
            XCTAssertTrue(source.contains(needle), "EntryLBSections 缺少：\(needle)")
        }
        for forbidden in [".shadow(", "glassEffect", "SectorMark", ".fileImporter(", "Divider("] {
            XCTAssertFalse(source.contains(forbidden), "EntryLBSections 命中禁用子串：\(forbidden)")
        }
        let chunks = source.components(separatedBy: "cornerRadius(").dropFirst()
        for chunk in chunks {
            let trimmed = chunk.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
            XCTAssertNotEqual(trimmed.first?.isNumber, true, "EntryLBSections 不得写数字 cornerRadius")
        }
    }

    @MainActor
    func testExternalInitDefaultsAndSubcategoryStaticContracts() {
        _ = EntrySheet()
        _ = EntrySheet(editingTxn: nil, prefill: nil, onSaved: { _ in }, onSavedTxn: { _ in })
        _ = EntrySheet(prefill: EntrySheetPrefill(amountMinor: 1200, payee: "虚构商家", hint: "预填"))
        _ = EntrySheet().environment(\.dynamicTypeSize, .accessibility2)

        XCTAssertEqual(EntrySheet.applyingSubcategory("午餐", to: "", previous: nil), "午餐")
        XCTAssertEqual(EntrySheet.applyingSubcategory("午餐", to: "盒饭", previous: nil), "午餐 · 盒饭")
        XCTAssertEqual(EntrySheet.removingSubcategory("午餐", from: "午餐 · 盒饭"), "盒饭")
        XCTAssertEqual(EntrySheet.removingKnownSubcategoryPrefixes(from: "午餐 · 盒饭"), "盒饭")
    }
}
