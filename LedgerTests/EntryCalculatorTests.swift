import XCTest
import Foundation
@testable import Ledger

/// K-5 精确四则计算器（从左到右）与记一笔脏检查纯函数测试。全部测试数据虚构。
final class EntryCalculatorTests: XCTestCase {

    private func type(_ text: String, into calc: inout EntryCalculator) {
        for ch in text {
            if ch == "." {
                calc.inputDecimalPoint()
            } else {
                calc.inputDigit(ch)
            }
        }
    }

    private static let fixedCategoryId = UUID(uuidString: "00000000-0000-0000-0000-0000000000C1")!
    private static let fixedAccountId = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!

    private func makeSnapshot(
        type: TxnType = .expense,
        amountMinor: Int64 = 0,
        hasPendingCalculation: Bool = false,
        categoryId: UUID? = nil,
        accountId: UUID? = nil,
        counterAccountId: UUID? = nil,
        occurredAt: Date = Date(timeIntervalSince1970: 1_800_000_000),
        isReimbursable: Bool = false,
        payee: String = "",
        note: String = ""
    ) -> EntryFormSnapshot {
        EntryFormSnapshot(
            type: type,
            amountMinor: amountMinor,
            hasPendingCalculation: hasPendingCalculation,
            categoryId: categoryId ?? Self.fixedCategoryId,
            accountId: accountId ?? Self.fixedAccountId,
            counterAccountId: counterAccountId,
            occurredAt: occurredAt,
            isReimbursable: isReimbursable,
            payee: payee,
            note: note
        )
    }

    // MARK: - 输入状态机

    func testInitialDefaultIsZero() {
        let calc = EntryCalculator()
        XCTAssertEqual(calc.displayText, "0")
        XCTAssertEqual(calc.currentMinor, 0)
        XCTAssertEqual(calc.effectiveMinor, 0)
        XCTAssertNil(calc.pendingOp)
        XCTAssertFalse(calc.hasError)
    }

    func testInitialWithMinorUsesRawText() {
        let calc = EntryCalculator(initialMinor: 12345)
        XCTAssertEqual(calc.displayText, Money.rawText(12345))
        XCTAssertEqual(calc.currentMinor, 12345)
        XCTAssertEqual(calc.effectiveMinor, 12345)
    }

    func testDigitInputAndLeadingZeroReplacement() {
        var calc = EntryCalculator()
        calc.inputDigit("0")
        XCTAssertEqual(calc.displayText, "0")
        calc.inputDigit("0")
        XCTAssertEqual(calc.displayText, "0")
        calc.inputDigit("5")
        XCTAssertEqual(calc.displayText, "5")
        calc.inputDigit("2")
        XCTAssertEqual(calc.displayText, "52")
        calc.inputDigit("a")
        calc.inputDigit("12")
        XCTAssertEqual(calc.displayText, "52")
    }

    func testDecimalPointRules() {
        var calc = EntryCalculator()
        calc.inputDecimalPoint()
        XCTAssertEqual(calc.displayText, "0.")
        calc.inputDecimalPoint()
        XCTAssertEqual(calc.displayText, "0.")
        calc.inputDigit("5")
        XCTAssertEqual(calc.displayText, "0.5")
        XCTAssertEqual(calc.currentMinor, 50)

        calc.clearAll()
        type("1..2", into: &calc)
        XCTAssertEqual(calc.displayText, "1.2")
    }

    func testMaxTwoFractionDigits() {
        var calc = EntryCalculator()
        type("1.2345", into: &calc)
        XCTAssertEqual(calc.displayText, "1.23")
        XCTAssertEqual(calc.currentMinor, 123)
    }

    func testIntegerDigitLimitPreventsOverflow() {
        var calc = EntryCalculator()
        type("999999999999999999", into: &calc)
        XCTAssertEqual(calc.displayText.count, EntryCalculator.maxIntegerDigits)
        XCTAssertEqual(calc.displayText, "999999999999")
        XCTAssertNotNil(Money.parse(calc.displayText))
    }

    func testBackspaceRemovesLastDigitAndFloorsAtZero() {
        var calc = EntryCalculator()
        type("123", into: &calc)
        calc.backspace()
        XCTAssertEqual(calc.displayText, "12")
        calc.backspace()
        XCTAssertEqual(calc.displayText, "1")
        calc.backspace()
        XCTAssertEqual(calc.displayText, "0")
        calc.backspace()
        XCTAssertEqual(calc.displayText, "0")
    }

    // MARK: - 从左到右四则

    func testPureAdditionChain() {
        var calc = EntryCalculator()
        type("10", into: &calc)
        XCTAssertEqual(calc.applyOperator(.plus), .success(1000))
        type("20", into: &calc)
        XCTAssertEqual(calc.applyOperator(.plus), .success(3000))
        type("30", into: &calc)
        XCTAssertEqual(calc.equals(), .success(6000))
        XCTAssertEqual(calc.currentMinor, 6000)
    }

    func testLeftToRight100Plus20Times2Is240Not140() {
        var calc = EntryCalculator()
        type("100", into: &calc)
        calc.applyOperator(.plus)
        type("20", into: &calc)
        XCTAssertEqual(calc.applyOperator(.multiply), .success(12000))
        type("2", into: &calc)
        XCTAssertEqual(calc.previewText, "(100 + 20) × 2 = 240")
        XCTAssertEqual(calc.effectiveMinor, 24000)
        XCTAssertEqual(calc.equals(), .success(24000))
        XCTAssertEqual(calc.previewText, "(100 + 20) × 2 = 240")
    }

    func testLeftToRight100Minus20DividedBy2Is40() {
        var calc = EntryCalculator()
        type("100", into: &calc)
        calc.applyOperator(.minus)
        type("20", into: &calc)
        XCTAssertEqual(calc.applyOperator(.divide), .success(8000))
        type("2", into: &calc)
        XCTAssertEqual(calc.previewText, "(100 − 20) ÷ 2 = 40")
        XCTAssertEqual(calc.equals(), .success(4000))
    }

    func testMultiplyThenAddLeftToRight() {
        var calc = EntryCalculator()
        type("100", into: &calc)
        calc.applyOperator(.multiply)
        type("2", into: &calc)
        calc.applyOperator(.plus)
        type("20", into: &calc)
        XCTAssertEqual(calc.previewText, "(100 × 2) + 20 = 220")
        XCTAssertEqual(calc.equals(), .success(22000))
    }

    func testDivisionTenByThreeRoundsToCents() {
        var calc = EntryCalculator()
        type("10", into: &calc)
        calc.applyOperator(.divide)
        type("3", into: &calc)
        XCTAssertEqual(calc.equals(), .success(333))
        XCTAssertEqual(calc.displayText, Money.rawText(333))
    }

    func testStepwiseRoundingOneDividedByThreeTimesThree() {
        // 每步结算到分：1/3 元 -> 33 分，再 ×3 -> 99 分（¥0.99）。
        var calc = EntryCalculator()
        type("1", into: &calc)
        calc.applyOperator(.divide)
        type("3", into: &calc)
        XCTAssertEqual(calc.applyOperator(.multiply), .success(33))
        type("3", into: &calc)
        XCTAssertEqual(calc.equals(), .success(99))
    }

    func testMultiplyDecimalFactorExact() {
        var calc = EntryCalculator()
        type("10", into: &calc)
        calc.applyOperator(.multiply)
        type("0.5", into: &calc)
        XCTAssertEqual(calc.equals(), .success(500))

        calc.setAmountMinor(1250)
        calc.applyOperator(.multiply)
        type("2", into: &calc)
        XCTAssertEqual(calc.equals(), .success(2500))
    }

    func testDivideHundredByTwoIsFiftyYuan() {
        var calc = EntryCalculator()
        type("100", into: &calc)
        calc.applyOperator(.divide)
        type("2", into: &calc)
        XCTAssertEqual(calc.equals(), .success(5000))
    }

    // MARK: - 除零与溢出保护

    func testDivisionByZeroPreviewAndOutcome() {
        var calc = EntryCalculator()
        type("10", into: &calc)
        calc.applyOperator(.divide)
        type("0", into: &calc)
        XCTAssertEqual(calc.previewText, "10 ÷ 0（不能除以 0）")
        XCTAssertNil(calc.effectiveMinor)
        XCTAssertTrue(calc.hasError)
        XCTAssertTrue(calc.errorMessage?.contains("0") == true)
        XCTAssertEqual(calc.equals(), .divisionByZero)
        XCTAssertEqual(calc.displayText, "0")
        XCTAssertEqual(calc.pendingOp, .divide)
    }

    func testDivisionByZeroRecoveryByTypingNonZeroDivisor() {
        var calc = EntryCalculator()
        type("10", into: &calc)
        calc.applyOperator(.divide)
        type("0", into: &calc)
        XCTAssertEqual(calc.equals(), .divisionByZero)
        calc.inputDigit("5")
        XCTAssertEqual(calc.displayText, "5")
        XCTAssertFalse(calc.hasError)
        XCTAssertEqual(calc.effectiveMinor, 200)
        XCTAssertEqual(calc.equals(), .success(200))
    }

    func testClearAllResetsEverything() {
        var calc = EntryCalculator()
        type("10", into: &calc)
        calc.applyOperator(.divide)
        type("0", into: &calc)
        calc.equals()
        calc.clearAll()
        XCTAssertEqual(calc.displayText, "0")
        XCTAssertNil(calc.accumulatorMinor)
        XCTAssertNil(calc.pendingOp)
        XCTAssertFalse(calc.hasError)
        XCTAssertEqual(calc.previewText, "")
        XCTAssertEqual(calc.effectiveMinor, 0)
    }

    func testMultiplicationOverflowReturnsOverflowWithoutTrap() {
        var calc = EntryCalculator()
        type("999999999999", into: &calc)
        calc.applyOperator(.multiply)
        type("999999999999", into: &calc)
        XCTAssertEqual(calc.equals(), .overflow)
        XCTAssertNil(calc.effectiveMinor)
        XCTAssertTrue(calc.hasError)
        XCTAssertEqual(calc.pendingOp, .multiply)
    }

    func testAdditionOverflowReturnsOverflowWithoutTrap() {
        var calc = EntryCalculator()
        calc.setAmountMinor(Int64.max - 50)
        calc.applyOperator(.plus)
        calc.inputDigit("1") // rhs = 100 分，使 (Int64.max - 50) + 100 溢出
        XCTAssertEqual(calc.equals(), .overflow)
        XCTAssertNil(calc.effectiveMinor)
        XCTAssertTrue(calc.hasError)
    }

    func testSubtractionUnderflowReturnsOverflowWithoutTrap() {
        var calc = EntryCalculator()
        calc.setAmountMinor(Int64.min + 50)
        calc.applyOperator(.minus)
        calc.inputDigit("1") // rhs = 100 分，使 (Int64.min + 50) - 100 下溢
        XCTAssertEqual(calc.equals(), .overflow)
        XCTAssertNil(calc.effectiveMinor)
    }

    // MARK: - waitingForOperand / effectiveMinor / 连续运算行为

    func testWaitingForOperandReplacesDisplayRatherThanAppending() {
        var calc = EntryCalculator()
        type("100", into: &calc)
        calc.applyOperator(.plus)
        XCTAssertTrue(calc.waitingForOperand)
        XCTAssertEqual(calc.displayText, Money.rawText(10000))
        calc.inputDigit("5")
        XCTAssertFalse(calc.waitingForOperand)
        XCTAssertEqual(calc.displayText, "5")
        XCTAssertEqual(calc.equals(), .success(10500))
    }

    func testSwitchingOperatorWhileWaitingDoesNotFoldTwice() {
        var calc = EntryCalculator()
        type("100", into: &calc)
        calc.applyOperator(.plus)
        calc.applyOperator(.plus)
        calc.applyOperator(.plus)
        XCTAssertEqual(calc.accumulatorMinor, 10000)
        XCTAssertEqual(calc.pendingOp, .plus)
        calc.applyOperator(.multiply)
        XCTAssertEqual(calc.accumulatorMinor, 10000)
        XCTAssertEqual(calc.pendingOp, .multiply)
        type("3", into: &calc)
        XCTAssertEqual(calc.equals(), .success(30000))
    }

    func testEffectiveMinorSettlesUnpressedEqualsForAllFourOps() {
        var calc = EntryCalculator()
        type("100", into: &calc)
        calc.applyOperator(.plus)
        type("20", into: &calc)
        XCTAssertEqual(calc.effectiveMinor, 12000)

        calc.setAmountMinor(10000)
        calc.applyOperator(.minus)
        type("20", into: &calc)
        XCTAssertEqual(calc.effectiveMinor, 8000)

        calc.setAmountMinor(10000)
        calc.applyOperator(.multiply)
        type("2", into: &calc)
        XCTAssertEqual(calc.effectiveMinor, 20000)

        calc.setAmountMinor(10000)
        calc.applyOperator(.divide)
        type("4", into: &calc)
        XCTAssertEqual(calc.effectiveMinor, 2500)
    }

    func testEffectiveMinorWhileWaitingForOperandUsesAccumulator() {
        var calc = EntryCalculator()
        type("100", into: &calc)
        calc.applyOperator(.plus)
        XCTAssertEqual(calc.effectiveMinor, 10000)
        calc.clearAll()
        type("10", into: &calc)
        calc.applyOperator(.divide)
        XCTAssertEqual(calc.effectiveMinor, 1000)
    }

    func testSetAmountMinorClearsPendingChainAndErrors() {
        var calc = EntryCalculator()
        type("100", into: &calc)
        calc.applyOperator(.plus)
        type("20", into: &calc)
        calc.setAmountMinor(8850)
        XCTAssertEqual(calc.displayText, "88.50")
        XCTAssertNil(calc.pendingOp)
        XCTAssertNil(calc.accumulatorMinor)
        XCTAssertEqual(calc.effectiveMinor, 8850)
        XCTAssertFalse(calc.hasError)
        XCTAssertEqual(calc.previewText, "")
    }

    func testResetForNextEntryClearsCalculator() {
        var calc = EntryCalculator(initialMinor: 4500)
        calc.applyOperator(.divide)
        type("0", into: &calc)
        calc.resetForNextEntry()
        XCTAssertEqual(calc.displayText, "0")
        XCTAssertNil(calc.pendingOp)
        XCTAssertEqual(calc.effectiveMinor, 0)
    }

    func testEqualsTwiceWithoutNewOperandIsIdempotent() {
        var calc = EntryCalculator()
        type("10", into: &calc)
        calc.applyOperator(.plus)
        type("5", into: &calc)
        XCTAssertEqual(calc.equals(), .success(1500))
        XCTAssertEqual(calc.equals(), .success(1500))
        XCTAssertEqual(calc.displayText, Money.rawText(1500))
    }

    func testDigitAfterEqualsStartsNewNumber() {
        var calc = EntryCalculator()
        type("5", into: &calc)
        calc.applyOperator(.plus)
        type("5", into: &calc)
        calc.equals()
        calc.inputDigit("7")
        XCTAssertEqual(calc.displayText, "7")
        XCTAssertEqual(calc.previewText, "")
        XCTAssertEqual(calc.equals(), .success(700))
    }

    func testOperatorAfterEqualsContinuesFromResult() {
        var calc = EntryCalculator()
        type("100", into: &calc)
        calc.applyOperator(.plus)
        type("20", into: &calc)
        calc.equals()
        calc.applyOperator(.multiply)
        type("2", into: &calc)
        XCTAssertEqual(calc.equals(), .success(24000))
    }

    func testBackspaceWhileWaitingCancelsPendingOperator() {
        var calc = EntryCalculator()
        type("50", into: &calc)
        calc.applyOperator(.plus)
        calc.backspace()
        XCTAssertNil(calc.pendingOp)
        XCTAssertEqual(calc.currentMinor, 5000)
        XCTAssertEqual(calc.effectiveMinor, 5000)
    }

    func testPreviewBasicAndSymbolUniqueness() {
        var calc = EntryCalculator()
        type("12.50", into: &calc)
        calc.applyOperator(.plus)
        type("20", into: &calc)
        XCTAssertEqual(calc.previewText, "12.50 + 20 = 32.50")
        XCTAssertEqual(EntryCalculator.leftToRightHint, "从左到右计算")
        XCTAssertEqual(CalcOp.plus.symbol, "+")
        XCTAssertEqual(CalcOp.minus.symbol, "−")
        XCTAssertEqual(CalcOp.multiply.symbol, "×")
        XCTAssertEqual(CalcOp.divide.symbol, "÷")
        XCTAssertEqual(Set(CalcOp.allCases.map(\.symbol)).count, 4)
    }

    // MARK: - 分类新建规则

    func testCategoryRulesValidation() {
        let existing = UUID()
        let candidates = [EntryCategoryCandidate(id: existing, name: "咖啡")]
        XCTAssertEqual(EntryCategoryRules.sanitizedName("  咖啡  "), "咖啡")
        XCTAssertTrue(EntryCategoryRules.canCreate(name: "手冲", existingNames: ["咖啡"]))
        XCTAssertFalse(EntryCategoryRules.canCreate(name: " 咖啡 ", existingNames: ["咖啡"]))
        XCTAssertFalse(EntryCategoryRules.canCreate(name: "   ", existingNames: ["咖啡"]))
        XCTAssertEqual(EntryCategoryRules.existingCategoryId(for: " 咖啡 ", in: candidates), existing)
        XCTAssertNil(EntryCategoryRules.existingCategoryId(for: "茶", in: candidates))
    }

    func testCategoryRulesNameCapPaletteAndEmoji() {
        let long = String(repeating: "甲", count: 20)
        XCTAssertEqual(EntryCategoryRules.sanitizedName(long).count, 12)
        XCTAssertEqual(EntryCategoryRules.paletteHexes.count, 6)
        XCTAssertEqual(EntryCategoryRules.colorHex(forExistingCount: 0), EntryCategoryRules.colorHex(forExistingCount: 6))
        XCTAssertTrue(EntryCategoryRules.paletteHexes.contains(EntryCategoryRules.colorHex(forExistingCount: 13)))
        XCTAssertEqual(EntryCategoryRules.suggestedEmoji(for: "加班咖啡"), "☕")
        XCTAssertEqual(EntryCategoryRules.suggestedEmoji(for: "完全冷门词"), "🏷️")
    }

    // MARK: - 脏检查纯函数（UI smoke #2 取消秒关核心保障）

    func testDirtyAutoPrefilledDefaultsAreClean() {
        let cat = UUID()
        let acc = UUID()
        let base = makeSnapshot(categoryId: cat, accountId: acc)
        let current = makeSnapshot(categoryId: cat, accountId: acc)
        XCTAssertFalse(EntryFormSnapshot.isFormDirty(current: current, baseline: base))
    }

    func testDirtyAmountInputMakesDirty() {
        let base = makeSnapshot(amountMinor: 0)
        let current = makeSnapshot(amountMinor: 100)
        XCTAssertTrue(EntryFormSnapshot.isFormDirty(current: current, baseline: base))
    }

    func testDirtyPendingCalculationMakesDirty() {
        let base = makeSnapshot(amountMinor: 1000, hasPendingCalculation: false)
        let current = makeSnapshot(amountMinor: 1000, hasPendingCalculation: true)
        XCTAssertTrue(EntryFormSnapshot.isFormDirty(current: current, baseline: base))
    }

    func testDirtyNoteAndPayeeMakeDirty() {
        let base = makeSnapshot()
        var current = makeSnapshot(note: "午餐")
        XCTAssertTrue(EntryFormSnapshot.isFormDirty(current: current, baseline: base))
        current = makeSnapshot(payee: "瑞幸")
        XCTAssertTrue(EntryFormSnapshot.isFormDirty(current: current, baseline: base))
    }

    func testDirtyReimburseToggleMakesDirty() {
        let base = makeSnapshot(isReimbursable: false)
        let current = makeSnapshot(isReimbursable: true)
        XCTAssertTrue(EntryFormSnapshot.isFormDirty(current: current, baseline: base))
    }

    func testDirtyRevertToBaselineBecomesClean() {
        let cat = UUID()
        let acc = UUID()
        let base = makeSnapshot(categoryId: cat, accountId: acc, payee: "A", note: "B")
        var current = makeSnapshot(amountMinor: 500, categoryId: UUID(), accountId: UUID(), payee: "C", note: "D")
        XCTAssertTrue(EntryFormSnapshot.isFormDirty(current: current, baseline: base))
        current = base
        XCTAssertFalse(EntryFormSnapshot.isFormDirty(current: current, baseline: base))
    }

    func testDirtyDateToleranceHalfSecondVsYesterday() {
        let base = makeSnapshot()
        let halfSecond = makeSnapshot(occurredAt: base.occurredAt.addingTimeInterval(0.5))
        XCTAssertFalse(EntryFormSnapshot.isFormDirty(current: halfSecond, baseline: base))
        let yesterday = makeSnapshot(occurredAt: base.occurredAt.addingTimeInterval(-86400))
        XCTAssertTrue(EntryFormSnapshot.isFormDirty(current: yesterday, baseline: base))
    }

    func testDirtyFallbackIgnoresAutoSelectedIds() {
        XCTAssertFalse(EntryFormSnapshot.fallbackNewFormIsDirty(amountMinor: 0, payee: "", note: ""))
        XCTAssertTrue(EntryFormSnapshot.fallbackNewFormIsDirty(amountMinor: 100, payee: "", note: ""))
        XCTAssertTrue(EntryFormSnapshot.fallbackNewFormIsDirty(amountMinor: 0, payee: "商家", note: ""))
        XCTAssertTrue(EntryFormSnapshot.fallbackNewFormIsDirty(amountMinor: 0, payee: "", note: "备注"))
    }

    func testDirtySelectionChangesAreDirty() {
        let base = makeSnapshot()
        XCTAssertTrue(EntryFormSnapshot.isFormDirty(current: makeSnapshot(type: .income), baseline: base))
        XCTAssertTrue(EntryFormSnapshot.isFormDirty(current: makeSnapshot(categoryId: UUID()), baseline: base))
        XCTAssertTrue(EntryFormSnapshot.isFormDirty(current: makeSnapshot(accountId: UUID()), baseline: base))
        XCTAssertTrue(EntryFormSnapshot.isFormDirty(current: makeSnapshot(counterAccountId: UUID()), baseline: base))
    }
}
