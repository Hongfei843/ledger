import XCTest
import Foundation
@testable import Ledger

final class PaymentMethodDetectorTests: XCTestCase {
    func testBankDebitCardWithTail() {
        let result = PaymentMethodDetector.detect(texts: [
            "付款成功",
            "中信银行储蓄卡1368",
            "¥35.00"
        ])
        XCTAssertEqual(result?.bankId, "citic")
        XCTAssertEqual(result?.accountType, .debit)
        XCTAssertEqual(result?.cardTail, "1368")
        XCTAssertEqual(result?.displayName, "中信银行 ··1368")
        XCTAssertEqual(result?.suggestedAccountName, "中信银行储蓄卡 1368")
    }

    func testCreditCardWithLabeledTail() {
        let result = PaymentMethodDetector.detect(texts: [
            "招商银行信用卡",
            "尾号 8888",
            "支付成功"
        ])
        XCTAssertEqual(result?.bankId, "cmb")
        XCTAssertEqual(result?.accountType, .credit)
        XCTAssertEqual(result?.cardTail, "8888")
    }

    func testAlipayPlatform() {
        let result = PaymentMethodDetector.detect(texts: ["支付宝余额宝", "付款成功 ¥20.00"])
        XCTAssertEqual(result?.bankId, "alipay")
        XCTAssertEqual(result?.accountType, .ewallet)
    }

    func testHuabeiIsBnpl() {
        let result = PaymentMethodDetector.detect(texts: ["花呗", "支付成功"])
        XCTAssertEqual(result?.bankId, "huabei")
        XCTAssertEqual(result?.accountType, .bnpl)
    }

    func testNoPaymentInfoReturnsNil() {
        XCTAssertNil(PaymentMethodDetector.detect(texts: ["收款方：星巴克", "¥35.00", "交易成功"]))
    }

}

final class CategorySeedTests: XCTestCase {
    /// v12（2026-12-23）收敛到 23 个支出一级：这里只守底线（不重名、不回流旧名），
    /// 具体名单与数量断言归 CategorySchemeTests。
    func testExpenseCategoryNamesUnique() {
        let names = SeedData.expenseCategories.map { $0.name }
        XCTAssertEqual(names.count, Set(names).count, "支出分类不能重名")
        XCTAssertTrue(names.contains("居住"), "房租/物业/水电燃气合并成「居住」")
        XCTAssertTrue(names.contains("日用买菜"), "v12 起日用与买菜鲜食合并为「日用买菜」")
        XCTAssertTrue(names.contains("服饰美容"), "v12 起服饰从日用拆回独立一级")
        XCTAssertTrue(names.contains("软件订阅"), "v12 起订阅改名「软件订阅」，覆盖会员/API/证书")
        XCTAssertFalse(names.contains("水电燃气"), "v12 起水电燃气并入「居住」")
        XCTAssertFalse(names.contains("装修家居"), "v12 起装修家居并入「居住」")
        XCTAssertFalse(names.contains("运动健身"), "v12 起运动健身并入「休闲娱乐」")
        XCTAssertFalse(names.contains("水费"), "水费并进「居住」")
        XCTAssertFalse(names.contains("电费"), "电费并进「居住」")
        XCTAssertFalse(names.contains("利息支出"), "利息已并入「金融」")
        XCTAssertFalse(names.contains("理发"), "理发已并入「生活服务」")
        XCTAssertFalse(names.contains("买菜"), "买菜已并入「日用买菜」")
        XCTAssertFalse(names.contains("打车"), "打车已并入「交通」")
        XCTAssertFalse(names.contains("房租"), "房租已并入「居住」")
    }

    /// 回归：分类种子的主题色必须互相区分，否则统计环形图会看成一片同色。
    func testCategoryColorsAreDistinct() {
        let expenseColors = SeedData.expenseCategories.map { $0.colorHex }
        let incomeColors = SeedData.incomeCategories.map { $0.colorHex }
        XCTAssertEqual(expenseColors.count, Set(expenseColors).count, "支出分类主题色不能重复")
        XCTAssertEqual(incomeColors.count, Set(incomeColors).count, "收入分类主题色不能重复")
        XCTAssertTrue(
            Set(expenseColors).isDisjoint(with: Set(incomeColors)),
            "支出与收入的主题色撞了，环形图两段会融成一段"
        )
    }

    func testIncomeCategoryNamesUnique() {
        let names = SeedData.incomeCategories.map { $0.name }
        XCTAssertEqual(names.count, Set(names).count, "收入分类不能重名")
        XCTAssertTrue(names.contains("工资"))
        XCTAssertTrue(names.contains("投资收益"), "分红/利息收入合并为「投资收益」")
        XCTAssertFalse(names.contains("分红"))
        XCTAssertLessThanOrEqual(names.count, 12)
    }
}
