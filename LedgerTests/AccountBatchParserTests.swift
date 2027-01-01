import XCTest
import Foundation
@testable import Ledger

/// 账户批量建账 / 批量校准测试（全部自编虚构数据，卡号若出现完整号码一律为 16 个 0）。
final class AccountBatchParserTests: XCTestCase {
    private func setups(_ text: String, context: LocalParseContext = LocalParseContext()) -> [AccountSetupDraft] {
        LocalLanguageKernel.parseAccountSetups(text, context: context)
    }

    private func calibrations(_ text: String, context: LocalParseContext = LocalParseContext()) -> [AccountCalibrationDraft] {
        LocalLanguageKernel.parseAccountCalibrations(text, context: context)
    }

    // MARK: - 建账基本场景

    func testCMBDebitTail1234BalanceSanQianEr() throws {
        let list = setups("招行储蓄卡尾号1234余额三千二")
        XCTAssertEqual(list.count, 1)
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.bankId, "cmb")
        XCTAssertEqual(d.bankKeyword, "招行")
        XCTAssertEqual(d.accountKindHint, .debit)
        XCTAssertEqual(d.cardTail, "1234")
        XCTAssertEqual(d.suggestedName, "招商储蓄卡")
        XCTAssertEqual(d.balanceMinor, 320000)
        XCTAssertFalse(d.isDebtBalance)
        XCTAssertEqual(d.openingBalanceMinor, 320000)
        XCTAssertTrue(d.warnings.isEmpty)
    }

    func testCMBDebitBalanceSanWanErIs32000Yuan() throws {
        // 数学口径：「三万二」= 32,000 元 = 3,200,000 分（区别于「三千二」= 3,200 元 = 320,000 分）。
        let list = setups("招行储蓄卡尾号1234余额三万二")
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.balanceMinor, 3_200_000)
        XCTAssertEqual(d.openingBalanceMinor, 3_200_000)
        XCTAssertEqual(d.cardTail, "1234")
    }

    func testCCBCreditDebtWuQianLiuBai() throws {
        let list = setups("建设银行的信用卡欠了五千六百块")
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.bankId, "ccb")
        XCTAssertEqual(d.bankKeyword, "建设银行")
        XCTAssertEqual(d.accountKindHint, .credit)
        XCTAssertTrue(d.isDebtBalance)
        XCTAssertEqual(d.balanceMinor, 560000)
        XCTAssertEqual(d.openingBalanceMinor, -560000)
    }

    func testWechatAndAlipayBalancesSplitIntoTwoAccounts() throws {
        let list = setups("微信零钱还有八百五，支付宝余额一千二")
        XCTAssertEqual(list.count, 2)
        let w = list[0]
        let a = list[1]
        XCTAssertEqual(w.bankId, "wechat")
        XCTAssertEqual(w.suggestedName, "微信零钱")
        XCTAssertEqual(w.accountKindHint, .ewallet)
        XCTAssertEqual(w.balanceMinor, 85000)
        XCTAssertEqual(w.openingBalanceMinor, 85000)

        XCTAssertEqual(a.bankId, "alipay")
        XCTAssertEqual(a.accountKindHint, .ewallet)
        XCTAssertEqual(a.balanceMinor, 120000)
        XCTAssertEqual(a.openingBalanceMinor, 120000)
    }

    func testCreditLimitIsNeverTreatedAsAssetOrDebt() throws {
        let list = setups("中行信用卡尾号0000额度五万")
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.bankId, "boc")
        XCTAssertEqual(d.cardTail, "0000")
        XCTAssertEqual(d.accountKindHint, .credit)
        XCTAssertNotEqual(d.balanceMinor, 5_000_000, "信用额度五万绝不能当成余额/资产")
        XCTAssertEqual(d.balanceMinor, 0)
        XCTAssertEqual(d.openingBalanceMinor, 0)
        XCTAssertTrue(d.warnings.contains(where: { $0.contains("额度") }))
    }

    func testCreditLimitMergedWithUsedLimitProducesDebtDraft() throws {
        // 「已用额度八千」续句并回上一账户：欠款 8000 元 = -800000 分，额度五万被忽略
        let list = setups("中行信用卡尾号0000额度五万，已用额度八千")
        XCTAssertEqual(list.count, 1)
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.bankId, "boc")
        XCTAssertEqual(d.cardTail, "0000")
        XCTAssertEqual(d.accountKindHint, .credit)
        XCTAssertTrue(d.isDebtBalance)
        XCTAssertEqual(d.balanceMinor, 800000)
        XCTAssertEqual(d.openingBalanceMinor, -800000)
    }

    func testStandaloneLimitOnlyPhraseWarnsInsteadOfUsingLimit() throws {
        let list = setups("额度五万")
        XCTAssertEqual(list.count, 1)
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.balanceMinor, 0)
        XCTAssertNotEqual(d.balanceMinor, 5_000_000)
        XCTAssertFalse(d.warnings.isEmpty)
    }

    func testAvailableCreditLimitAlsoNotBalance() throws {
        let list = setups("招行信用卡可用额度两万")
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.accountKindHint, .credit)
        XCTAssertEqual(d.balanceMinor, 0)
        XCTAssertFalse(d.warnings.isEmpty)
    }

    func testCashBalance() throws {
        let list = setups("现金有一千五")
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.accountKindHint, .cash)
        XCTAssertEqual(d.suggestedName, "现金")
        XCTAssertEqual(d.bankId, "cash")
        XCTAssertEqual(d.balanceMinor, 150000)
        XCTAssertEqual(d.openingBalanceMinor, 150000)
        XCTAssertFalse(d.isDebtBalance)
    }

    func testHuaBeiDebtMapsToBNPL() throws {
        let list = setups("花呗欠一千二百五")
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.accountKindHint, .bnpl)
        XCTAssertEqual(d.bankId, "huabei")
        XCTAssertEqual(d.suggestedName, "花呗")
        XCTAssertTrue(d.isDebtBalance)
        XCTAssertEqual(d.balanceMinor, 125000)
        XCTAssertEqual(d.openingBalanceMinor, -125000)
    }

    func testBaiTiaoDebtMapsToBNPL() throws {
        let list = setups("京东白条欠八百")
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.accountKindHint, .bnpl)
        XCTAssertEqual(d.bankId, "jdbt")
        XCTAssertEqual(d.openingBalanceMinor, -80000)
    }

    func testBankCardWithDebtKeywordInfersCreditKind() throws {
        let list = setups("招行卡欠三千")
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.bankId, "cmb")
        XCTAssertEqual(d.accountKindHint, .credit)
        XCTAssertEqual(d.openingBalanceMinor, -300000)
    }

    func testCardTailPatterns() throws {
        XCTAssertEqual(try XCTUnwrap(setups("招行卡后四位1234余额五百").first).cardTail, "1234")
        XCTAssertEqual(try XCTUnwrap(setups("建行卡1234尾号余额八百").first).cardTail, "1234")
        XCTAssertEqual(try XCTUnwrap(setups("工行储蓄卡尾号0000余额一千").first).cardTail, "0000")
        XCTAssertEqual(try XCTUnwrap(setups("农行储蓄卡后四位5678余额三千").first).cardTail, "5678")
    }

    func testBankKeywordToBankIdMappingTable() {
        let cases: [(String, String)] = [
            ("工商银行储蓄卡余额一百", "icbc"),
            ("农业银行储蓄卡余额一百", "abc"),
            ("中国银行储蓄卡余额一百", "boc"),
            ("交通银行储蓄卡余额一百", "bocom"),
            ("邮储银行储蓄卡余额一百", "psbc"),
            ("中信银行信用卡余额一百", "citic"),
            ("浦发银行储蓄卡余额一百", "spdb"),
            ("民生银行储蓄卡余额一百", "cmbc"),
            ("兴业银行储蓄卡余额一百", "cib"),
            ("光大银行储蓄卡余额一百", "ceb"),
            ("华夏银行储蓄卡余额一百", "hxb"),
            ("广发银行储蓄卡余额一百", "cgb"),
            ("平安银行储蓄卡余额一百", "pab")
        ]
        for (text, expectedId) in cases {
            XCTAssertEqual(setups(text).first?.bankId, expectedId, "银行映射错误：\(text)")
        }
    }

    func testLQTAndYEBMapToOwnEWalletPresets() throws {
        let lqt = try XCTUnwrap(setups("零钱通余额三千二").first)
        XCTAssertEqual(lqt.bankId, "lqt")
        XCTAssertEqual(lqt.accountKindHint, .ewallet)
        XCTAssertEqual(lqt.balanceMinor, 320000)
        XCTAssertEqual(lqt.openingBalanceMinor, 320000)

        let yeb = try XCTUnwrap(setups("余额宝还有两千五").first)
        XCTAssertEqual(yeb.bankId, "yeb")
        XCTAssertEqual(yeb.accountKindHint, .ewallet)
        XCTAssertEqual(yeb.balanceMinor, 250000)
    }

    func testTransitCardMapsToPrepaid() throws {
        let list = setups("公交交通卡余额五十")
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.accountKindHint, .prepaid)
        XCTAssertEqual(d.balanceMinor, 5000)
    }

    func testOverpaymentIsPositiveAssetInSetup() throws {
        let list = setups("招行信用卡溢缴八百")
        let d = try XCTUnwrap(list.first)
        XCTAssertFalse(d.isDebtBalance, "溢缴款是资产，不是欠款")
        XCTAssertEqual(d.balanceMinor, 80000)
        XCTAssertEqual(d.openingBalanceMinor, 80000)
    }

    func testOverdraftMapsToNegativeOpeningInSetup() throws {
        let list = setups("招行卡透支五百")
        let d = try XCTUnwrap(list.first)
        XCTAssertEqual(d.balanceMinor, 50000)
        XCTAssertTrue(d.isDebtBalance)
        XCTAssertEqual(d.openingBalanceMinor, -50000)
    }

    func testAccountSetupModeStrictlyIgnoresExpenseSentences() {
        XCTAssertTrue(setups("午饭花了32块").isEmpty)
        XCTAssertTrue(setups("超市买了200").isEmpty)
        XCTAssertTrue(setups("打车18块5").isEmpty)
        XCTAssertTrue(AccountBatchParser.parseSetup("午饭花了32块").isEmpty)
    }

    func testAccountCalibrationModeStrictlyIgnoresExpenseSentences() {
        XCTAssertTrue(calibrations("午饭花了32块").isEmpty)
        XCTAssertTrue(calibrations("工资到账5000").isEmpty)
    }

    func testSetupDraftNeverExposesTransactionFieldsByDesign() throws {
        // 类型层面 AccountSetupDraft 只有账户字段与期初；断言期初恒等式
        let d = try XCTUnwrap(setups("微信零钱还有八百五").first)
        XCTAssertEqual(d.openingBalanceMinor, d.isDebtBalance ? -d.balanceMinor : d.balanceMinor)
    }

    // MARK: - 校准纯函数与草稿差额（带符号！绝不取 abs）

    func testCalibrationAdjustmentPureFunctionPositiveAndNegative() {
        XCTAssertEqual(LocalLanguageKernel.calibrationAdjustmentMinor(targetSignedMinor: 100000, currentSignedMinor: 80000), 20000)
        // 当前余额偏高时，必须返回负差额 -20000 才能把余额减下去；若取 abs 会得到 +20000 越调越偏！
        XCTAssertEqual(LocalLanguageKernel.calibrationAdjustmentMinor(targetSignedMinor: 80000, currentSignedMinor: 100000), -20000)
        XCTAssertNil(LocalLanguageKernel.calibrationAdjustmentMinor(targetSignedMinor: 50000, currentSignedMinor: 50000))
    }

    func testCalibrationAdjustmentOnNegativeDebtBalances() {
        // 欠 300 → 欠 500：余额从 -30000 到 -50000，需要写 amountMinor = -20000 的 adjustment
        XCTAssertEqual(LocalLanguageKernel.calibrationAdjustmentMinor(targetSignedMinor: -50000, currentSignedMinor: -30000), -20000)
        // 欠 500 → 欠 300：需要写 +20000
        XCTAssertEqual(LocalLanguageKernel.calibrationAdjustmentMinor(targetSignedMinor: -30000, currentSignedMinor: -50000), 20000)
        XCTAssertNil(LocalLanguageKernel.calibrationAdjustmentMinor(targetSignedMinor: -50000, currentSignedMinor: -50000))
    }

    func testCalibrationAdjustmentNeverOverflowsOnExtremeInt64() throws {
        let up = try XCTUnwrap(LocalLanguageKernel.calibrationAdjustmentMinor(targetSignedMinor: Int64.max, currentSignedMinor: Int64.min))
        XCTAssertGreaterThan(up, 0)
        let down = try XCTUnwrap(LocalLanguageKernel.calibrationAdjustmentMinor(targetSignedMinor: Int64.min, currentSignedMinor: Int64.max))
        XCTAssertLessThan(down, 0)
        XCTAssertEqual(LocalLanguageKernel.calibrationAdjustmentMinor(targetSignedMinor: Int64.min, currentSignedMinor: Int64.min), nil)
    }

    func testCalibrationDraftPropertiesPreserveSignAndInvariant() throws {
        let ctx = LocalParseContext(currentSignedBalanceMinor: 550000)
        let draft = try XCTUnwrap(calibrations("招行卡余额五千", context: ctx).first)
        XCTAssertEqual(draft.targetSignedBalanceMinor, 500000)
        XCTAssertEqual(draft.currentSignedBalanceMinor, 550000)
        XCTAssertEqual(draft.adjustmentAmountMinor, -50000)
        XCTAssertEqual(draft.adjustmentDeltaMinor, -50000)
        XCTAssertEqual(draft.adjustmentMagnitudeMinor, 50000, "Magnitude 仅供展示，写库必须用 adjustmentAmountMinor")
        let current = try XCTUnwrap(draft.currentSignedBalanceMinor)
        let delta = try XCTUnwrap(draft.adjustmentAmountMinor)
        XCTAssertEqual(current + delta, draft.targetSignedBalanceMinor, "BalanceService: balance += txn.amountMinor")
        // 账户识别信息透传
        XCTAssertEqual(draft.bankId, "cmb")
        XCTAssertEqual(draft.setup.bankId, "cmb")
        XCTAssertEqual(draft.accountKindHint, .debit)
    }

    func testCalibrationUpwardOnDebitAccount() throws {
        let ctx = LocalParseContext(currentSignedBalanceMinor: 450000)
        let draft = try XCTUnwrap(calibrations("招行卡余额五千", context: ctx).first)
        XCTAssertEqual(draft.adjustmentAmountMinor, 50000)
    }

    func testCalibrationOnCreditDebtSignedDelta() throws {
        // 欠 4000（-400000）校准到欠 5000（-500000）→ 差额 -100000（再减 1000 元），若用 abs 会加回 -300000 越调越偏
        let ctx = LocalParseContext(currentSignedBalanceMinor: -400000)
        let draft = try XCTUnwrap(calibrations("建行信用卡欠五千", context: ctx).first)
        XCTAssertEqual(draft.targetSignedBalanceMinor, -500000)
        XCTAssertEqual(draft.adjustmentAmountMinor, -100000)
        let current = try XCTUnwrap(draft.currentSignedBalanceMinor)
        XCTAssertEqual(current + (draft.adjustmentAmountMinor ?? 0), -500000)
    }

    func testCalibrationOverpaymentTargetPositive() throws {
        let ctx = LocalParseContext(currentSignedBalanceMinor: 0)
        let draft = try XCTUnwrap(calibrations("招行信用卡溢缴八百", context: ctx).first)
        XCTAssertEqual(draft.targetSignedBalanceMinor, 80000)
        XCTAssertEqual(draft.adjustmentAmountMinor, 80000)
    }

    func testCalibrationZeroDeltaProducesNilAdjustment() throws {
        let ctx = LocalParseContext(currentSignedBalanceMinor: 500000)
        let draft = try XCTUnwrap(calibrations("招行卡余额五千", context: ctx).first)
        XCTAssertNil(draft.adjustmentAmountMinor)
        XCTAssertNil(draft.adjustmentDeltaMinor)
    }

    func testCalibrationWithoutCurrentBalanceProducesWarningAndNilAdjustment() throws {
        let draft = try XCTUnwrap(calibrations("招行卡余额五千").first)
        XCTAssertNil(draft.currentSignedBalanceMinor)
        XCTAssertNil(draft.adjustmentAmountMinor)
        XCTAssertTrue(draft.warnings.contains(where: { $0.contains("当前余额") }))
    }

    func testCalibrationWithOnlyCreditLimitNeverZeroesAccount() throws {
        let ctx = LocalParseContext(currentSignedBalanceMinor: 123456)
        let draft = try XCTUnwrap(calibrations("中行信用卡额度五万", context: ctx).first)
        XCTAssertFalse(draft.hasExplicitTargetBalance)
        XCTAssertNil(draft.adjustmentAmountMinor, "只有信用额度时绝不产校准流水，避免把真实余额误调成 0")
        XCTAssertFalse(draft.warnings.isEmpty)
    }

    func testCalibrationExplicitCurrentAndTargetInUtterance() throws {
        let draft = try XCTUnwrap(calibrations("招行卡当前余额四千八，校准到五千").first)
        XCTAssertEqual(draft.currentSignedBalanceMinor, 480000)
        XCTAssertEqual(draft.targetSignedBalanceMinor, 500000)
        XCTAssertEqual(draft.adjustmentAmountMinor, 20000)
    }

    func testCalibrationLookupCurrentByCardTailMap() throws {
        let ctx = LocalParseContext(currentBalancesMinor: ["1234": 480000])
        let draft = try XCTUnwrap(calibrations("招行卡尾号1234余额五千", context: ctx).first)
        XCTAssertEqual(draft.cardTail, "1234")
        XCTAssertEqual(draft.currentSignedBalanceMinor, 480000)
        XCTAssertEqual(draft.adjustmentAmountMinor, 20000)
    }

    func testAccountBatchParserFacadeDelegatesCorrectly() throws {
        XCTAssertEqual(AccountBatchParser.parseSetup("现金有一千五"), LocalLanguageKernel.parseAccountSetups("现金有一千五"))
        let ctx = LocalParseContext(currentSignedBalanceMinor: 100000)
        XCTAssertEqual(AccountBatchParser.parseCalibration("现金有一千五", context: ctx), LocalLanguageKernel.parseAccountCalibrations("现金有一千五", context: ctx))
        XCTAssertEqual(AccountBatchParser.calibrationAdjustmentMinor(targetSignedMinor: 150000, currentSignedMinor: 100000), 50000)
        XCTAssertNil(AccountBatchParser.calibrationAdjustmentMinor(targetSignedMinor: 100000, currentSignedMinor: 100000))
    }

    func testAccountBatchParserSupportsUnifiedParseEntryStrictCases() {
        if case .accountSetup(let list) = LocalLanguageKernel.parse("现金有一千五", mode: .accountSetup) {
            XCTAssertEqual(list.count, 1)
        } else {
            XCTFail("mode = .accountSetup 必须返回 .accountSetup case")
        }
        if case .accountCalibration(let list) = LocalLanguageKernel.parse("现金有一千五", mode: .accountCalibration) {
            XCTAssertEqual(list.count, 1)
        } else {
            XCTFail("mode = .accountCalibration 必须返回 .accountCalibration case")
        }
    }
}
