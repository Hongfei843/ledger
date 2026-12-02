import XCTest
@testable import Ledger

final class AccountHintTests: XCTestCase {
    func testDebitCard() {
        let hint = AccountHint.parse("招商银行储蓄卡(4163)")
        XCTAssertEqual(hint?.bankName, "招商银行")
        XCTAssertEqual(hint?.cardKind, "储蓄卡")
        XCTAssertEqual(hint?.tail, "4163")
        XCTAssertEqual(hint?.accountType, .debit)
        XCTAssertEqual(hint?.displayName, "招商银行储蓄卡(4163)")
        XCTAssertTrue(hint?.isUsable == true)
    }

    func testCreditCardIsLiability() {
        let hint = AccountHint.parse("中信银行信用卡(5173)")
        XCTAssertEqual(hint?.cardKind, "信用卡")
        XCTAssertEqual(hint?.accountType, .credit)
        XCTAssertEqual(hint?.displayName, "中信银行信用卡(5173)")
    }

    func testWallets() {
        XCTAssertEqual(AccountHint.parse("零钱")?.walletName, "微信零钱")
        XCTAssertEqual(AccountHint.parse("零钱")?.accountType, .ewallet)
        XCTAssertEqual(AccountHint.parse("账户余额")?.walletName, "支付宝余额")
        XCTAssertEqual(AccountHint.parse("余额宝")?.accountType, .investment)
        XCTAssertEqual(AccountHint.parse("花呗")?.accountType, .bnpl)
        XCTAssertEqual(AccountHint.parse("分付")?.walletName, "微信分付")
    }

    func testPromotionSuffixIsStripped() {
        let hint = AccountHint.parse("余额宝&立减 1.00")
        XCTAssertEqual(hint?.walletName, "余额宝")
        XCTAssertEqual(hint?.raw, "余额宝&立减 1.00")
    }

    func testUnusableValues() {
        XCTAssertNil(AccountHint.parse("/"))
        XCTAssertNil(AccountHint.parse(""))
        XCTAssertNil(AccountHint.parse("   "))
        XCTAssertNil(AccountHint.parse("某个不认识的支付方式"))
    }

    func testBankWithoutTail() {
        let hint = AccountHint.parse("中国银行")
        XCTAssertEqual(hint?.bankName, "中国银行")
        XCTAssertEqual(hint?.accountType, .debit)
        XCTAssertEqual(hint?.displayName, "中国银行")
    }

    /// 同一张钱包卡在不同账单里的叫法必须并成一个（1.0.287 出现过「花呗 + 蚂蚁花呗」两个账户）。
    func testCanonicalMergesPlatformAliases() {
        XCTAssertEqual(AccountHint.canonical("蚂蚁花呗"), "花呗")
        XCTAssertEqual(AccountHint.canonical("花呗"), "花呗")
        XCTAssertEqual(AccountHint.canonical("支付宝余额"), "余额")
        XCTAssertEqual(AccountHint.canonical("账户余额"), "余额")
        XCTAssertEqual(AccountHint.canonical("微信零钱"), "零钱")
        XCTAssertEqual(AccountHint.canonical("微信分付"), "分付")
        // 银行账户名不能被误伤
        XCTAssertEqual(AccountHint.canonical("招商银行储蓄卡(4163)"), "招商银行储蓄卡(4163)")
        XCTAssertEqual(AccountHint.canonicalKey("CMB  "), "cmb")
    }
}
