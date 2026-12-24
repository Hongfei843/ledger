import XCTest
@testable import Ledger

final class CategoryMatcherTests: XCTestCase {
    private let bookId = UUID()

    /// v13 的 27 个支出一级（2026-12-24：水电燃气拆开、娱乐运动分开、买菜归餐饮、服饰鞋包、数码独立）。
    private func categories() -> [Ledger.Category] {
        ["餐饮", "日用", "服饰鞋包", "数码", "交通", "居住", "水费", "电费", "燃气费", "通讯",
         "软件订阅", "购物", "医疗", "娱乐", "运动", "旅行", "教育", "人情往来", "生活服务",
         "保险", "金融", "闲置", "宠物", "母婴", "报销", "转账", "其他"]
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
        XCTAssertEqual(CategoryMatcher.match(name: "电费", kind: .expense, categories: pool)?.name, "电费")
        XCTAssertEqual(CategoryMatcher.match(name: "网约车", kind: .expense, categories: pool)?.name, "交通")
        XCTAssertEqual(CategoryMatcher.match(name: "理发", kind: .expense, categories: pool)?.name, "生活服务")
        XCTAssertEqual(CategoryMatcher.match(name: "提现手续费", kind: .expense, categories: pool)?.name, "金融")
        XCTAssertEqual(CategoryMatcher.match(name: "手机费", kind: .expense, categories: pool)?.name, "通讯")
        XCTAssertEqual(CategoryMatcher.match(name: "盒马超市", kind: .expense, categories: pool)?.name, "日用")
        // 真实账单校准（2026-12-23）：这几条是用户点名要改的
        XCTAssertEqual(CategoryMatcher.match(name: "Type-C 充电器", kind: .expense, categories: pool)?.name, "数码")
        XCTAssertEqual(CategoryMatcher.match(name: "iPhone 手机壳 贴膜", kind: .expense, categories: pool)?.name, "数码")
        XCTAssertEqual(CategoryMatcher.match(name: "DeepSeek API 充值", kind: .expense, categories: pool)?.name, "软件订阅")
        XCTAssertEqual(CategoryMatcher.match(name: "自签证书续期", kind: .expense, categories: pool)?.name, "软件订阅")
        XCTAssertEqual(CategoryMatcher.match(name: "水费自动缴费", kind: .expense, categories: pool)?.name, "水费")
        XCTAssertEqual(CategoryMatcher.match(name: "手枪腿", kind: .expense, categories: pool)?.name, "餐饮")
        XCTAssertEqual(CategoryMatcher.match(name: "闲鱼分账", kind: .expense, categories: pool)?.name, "闲置")
        // v13 拆分校准（2026-12-24）
        XCTAssertEqual(CategoryMatcher.match(name: "买菜", kind: .expense, categories: pool)?.name, "餐饮")
        XCTAssertEqual(CategoryMatcher.match(name: "运动鞋", kind: .expense, categories: pool)?.name, "服饰鞋包")
        XCTAssertEqual(CategoryMatcher.match(name: "健身房", kind: .expense, categories: pool)?.name, "运动")
        XCTAssertEqual(CategoryMatcher.match(name: "电影票", kind: .expense, categories: pool)?.name, "娱乐")
        XCTAssertEqual(CategoryMatcher.match(name: "天然气", kind: .expense, categories: pool)?.name, "燃气费")
    }

    /// 2026-12-23 新增：支付宝/银行的粗分类（商业服务 / 充值缴费 / 消费 / 其他）必须让位给明细里的真实线索。
    func testDetailTextWinsOverCoarseCategoryHint() {
        let pool = categories()
        let cases: [(hint: String, detail: String, expected: String)] = [
            ("商业服务", "杭州深度求索 DeepSeek-API服务", "软件订阅"),
            ("充值缴费", "南昌水业 水费自动缴费-示例小区", "水费"),
            ("充值缴费", "国网汇通金财 网上国网", "电费"),
            ("其他", "示例用户 闲鱼序列号验机报告订单", "闲置"),
            ("消费", "示例平台支付-示例服饰 4******0000/***服饰", "服饰鞋包"),
            ("消费", "示例平台支付-示例生鲜专营店 4******0000/***营店", "餐饮"),
            ("消费", "抖音支付-抖音生活服务/所见所得-示例区示例餐饮店", "餐饮"),
            ("消费", "拼多多-示例饰品小店 4******0000/***店", "购物"),
            ("缴费", "财付通-微信支付-示例速通科技有限公司", "交通"),
            ("消费", "示例平台支付-示例数码配件 4******0000/***配件", "数码"),
            ("消费", "示例酒店管理有限公司", "旅行")
        ]
        for item in cases {
            XCTAssertEqual(
                CategoryMatcher.match(name: item.hint, kind: .expense, categories: pool, detail: item.detail)?.name,
                item.expected,
                "「\(item.hint)」+「\(item.detail)」应该落到「\(item.expected)」"
            )
        }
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
            ("服饰装扮", "服饰鞋包"),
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
            ("惜食魔法袋 新力有家(示例店)魔法袋", "餐饮"),
            ("煌上煌 C00000-直属示例店", "餐饮"),
            ("示例猪脚饭（示例路店）", "餐饮"),
            ("示例区示例牛肉汤店（个体工商户）", "餐饮"),
            ("鸡柳鸡排-示例热卤", "餐饮"),
            ("示例花园停车场-赣A00000", "交通"),
            ("示例市政停车管理有限公司 临时占道-消费", "交通"),
            ("示例复印室 收款方备注:二维码收款", "生活服务"),
            ("示例物流科技有限公司 闲鱼寄件-寄件费", "生活服务"),
            ("益丰大药房", "医疗"),
            ("中国电信 预存款（不可电话代扣）", "通讯"),
            ("面膜", "服饰鞋包")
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
