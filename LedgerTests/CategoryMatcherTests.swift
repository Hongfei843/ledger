import XCTest
@testable import Ledger

final class CategoryMatcherTests: XCTestCase {
    private let bookId = UUID()

    /// v11 的 25 个支出一级里最常用的那批。
    private func categories() -> [Ledger.Category] {
        ["餐饮", "日用", "交通", "居住", "通讯", "购物", "娱乐", "医疗", "教育", "人情往来", "旅行", "数码",
         "宠物", "母婴", "保险", "金融", "生活服务", "装修家居", "运动健身", "报销", "转账", "订阅", "水电燃气", "闲置", "其他"]
            .map { Ledger.Category(bookId: bookId, name: $0, kind: .expense) }
    }

    func testExactNameWins() {
        let pool = categories()
        let matched = CategoryMatcher.match(name: "交通", kind: .expense, categories: pool)
        XCTAssertEqual(matched?.name, "交通")
    }

    func testKeywordMapping() {
        let pool = categories()
        XCTAssertEqual(CategoryMatcher.match(name: "咖啡奶茶", kind: .expense, categories: pool)?.name, "餐饮")
        XCTAssertEqual(CategoryMatcher.match(name: "电费", kind: .expense, categories: pool)?.name, "水电燃气")
        XCTAssertEqual(CategoryMatcher.match(name: "网约车", kind: .expense, categories: pool)?.name, "交通")
        XCTAssertEqual(CategoryMatcher.match(name: "理发", kind: .expense, categories: pool)?.name, "生活服务")
        XCTAssertEqual(CategoryMatcher.match(name: "提现手续费", kind: .expense, categories: pool)?.name, "金融")
        XCTAssertEqual(CategoryMatcher.match(name: "手机费", kind: .expense, categories: pool)?.name, "通讯")
        XCTAssertEqual(CategoryMatcher.match(name: "盒马超市", kind: .expense, categories: pool)?.name, "日用")
        // 真实账单校准（2026-12-02）：这几条是用户点名要改的
        XCTAssertEqual(CategoryMatcher.match(name: "Type-C 充电器", kind: .expense, categories: pool)?.name, "数码")
        XCTAssertEqual(CategoryMatcher.match(name: "iPhone 手机壳 贴膜", kind: .expense, categories: pool)?.name, "购物")
        XCTAssertEqual(CategoryMatcher.match(name: "DeepSeek API 充值", kind: .expense, categories: pool)?.name, "订阅")
        XCTAssertEqual(CategoryMatcher.match(name: "自签证书续期", kind: .expense, categories: pool)?.name, "订阅")
        XCTAssertEqual(CategoryMatcher.match(name: "水费自动缴费", kind: .expense, categories: pool)?.name, "水电燃气")
        XCTAssertEqual(CategoryMatcher.match(name: "手枪腿", kind: .expense, categories: pool)?.name, "餐饮")
        XCTAssertEqual(CategoryMatcher.match(name: "闲鱼分账", kind: .expense, categories: pool)?.name, "闲置")
    }

    /// 支付宝自带的 16 个分类必须能落到一级，不能靠兜底。
    func testAlipayCategoryNamesMapToPrimary() {
        let pool = categories()
        let cases: [(String, String)] = [
            ("餐饮美食", "餐饮"),
            ("日用百货", "日用"),
            ("数码电器", "数码"),
            ("爱车养车", "交通"),
            ("充值缴费", "通讯"),
            ("文化休闲", "娱乐"),
            ("医疗健康", "医疗"),
            ("服饰装扮", "购物"),
            ("商业服务", "生活服务"),
            ("投资理财", "转账"),
            ("信用借还", "转账"),
            ("账户存取", "转账"),
            ("其他", "其他")
        ]
        for (input, expected) in cases {
            XCTAssertEqual(
                CategoryMatcher.match(name: input, kind: .expense, categories: pool)?.name,
                expected,
                "「\(input)」应该落到「\(expected)」"
            )
        }
    }

    /// 2026-12 真账单跑出来的写法：这些商户名以前全部落到「其他」。
    func testRealMerchantNamesFromStatements() {
        let pool = categories()
        let cases: [(String, String)] = [
            ("惜食魔法袋 新力有家(青云明珠店)魔法袋", "餐饮"),
            ("煌上煌 C00125-直属青云明珠店", "餐饮"),
            ("文大强猪脚饭（文教路店）", "餐饮"),
            ("东湖区豫洛香牛肉汤店（个体工商户）", "餐饮"),
            ("鸡柳鸡排-小胖热卤", "餐饮"),
            ("富源花园停车场-赣FD12101", "交通"),
            ("南昌市政停车管理有限公司 临时占道-消费", "交通"),
            ("蓝剑复印室 收款方备注:二维码收款", "生活服务"),
            ("淘天物流科技有限公司 闲鱼寄件-寄件费", "生活服务"),
            ("益丰大药房", "医疗"),
            ("中国电信 预存款（不可电话代扣）", "通讯"),
            ("面膜", "购物")
        ]
        for (input, expected) in cases {
            XCTAssertEqual(
                CategoryMatcher.match(name: input, kind: .expense, categories: pool)?.name,
                expected,
                "「\(input)」应该落到「\(expected)」"
            )
        }
    }

    /// 卖出旧手机应该进「闲置收入」，而不是「转账收入」。
    func testSoldPhoneGoesToIdleIncome() {
        let pool = [
            Ledger.Category(bookId: bookId, name: "转账收入", kind: .income),
            Ledger.Category(bookId: bookId, name: "闲置收入", kind: .income),
            Ledger.Category(bookId: bookId, name: "其他收入", kind: .income)
        ]
        XCTAssertEqual(CategoryMatcher.match(name: "红米 Redmi 14C 黑色 4G + 64G", kind: .income, categories: pool)?.name, "闲置收入")
        XCTAssertEqual(CategoryMatcher.match(name: "iPhone 17 Pro Max 512G 国行 银色", kind: .income, categories: pool)?.name, "闲置收入")
        XCTAssertEqual(CategoryMatcher.match(name: "闲鱼转账", kind: .income, categories: pool)?.name, "闲置收入")
    }

    func testUnknownFallsBackToOther() {
        let pool = categories()
        let matched = CategoryMatcher.match(name: "某个不存在的分类", kind: .expense, categories: pool)
        XCTAssertEqual(matched?.name, "其他")
    }

    func testIncomeMapping() {
        let pool = [
            Ledger.Category(bookId: bookId, name: "工资", kind: .income),
            Ledger.Category(bookId: bookId, name: "奖金", kind: .income),
            Ledger.Category(bookId: bookId, name: "投资收益", kind: .income),
            Ledger.Category(bookId: bookId, name: "其他收入", kind: .income)
        ]
        XCTAssertEqual(CategoryMatcher.match(name: "月薪", kind: .income, categories: pool)?.name, "工资")
        XCTAssertEqual(CategoryMatcher.match(name: "年终奖", kind: .income, categories: pool)?.name, "奖金")
        XCTAssertEqual(CategoryMatcher.match(name: "余额宝收益", kind: .income, categories: pool)?.name, "投资收益")
        XCTAssertEqual(CategoryMatcher.match(name: "不认识", kind: .income, categories: pool)?.name, "其他收入")
    }

    func testDoesNotCrossKind() {
        let pool = [
            Ledger.Category(bookId: bookId, name: "餐饮", kind: .expense),
            Ledger.Category(bookId: bookId, name: "其他收入", kind: .income)
        ]
        // 支出名不能匹配到收入分类
        let matched = CategoryMatcher.match(name: "餐饮", kind: .income, categories: pool)
        XCTAssertEqual(matched?.name, "其他收入")
    }
}
