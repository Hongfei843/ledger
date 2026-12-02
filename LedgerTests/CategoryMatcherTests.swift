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
