import Foundation
import SwiftData

// MARK: - 词法目录（分类 / 账户 / 已学商家规则）

struct CaptureCatalog {
    struct CategoryRef: Equatable {
        let id: UUID
        let name: String
        let kind: CategoryKind
    }

    struct AccountRef: Equatable {
        let id: UUID
        let name: String
        let bankId: String?
        let cardTail: String?
        let type: AccountType

        var displayName: String {
            if let cardTail, !cardTail.isEmpty { return "\(name) ••\(cardTail)" }
            return name
        }
    }

    var categories: [CategoryRef] = []
    var accounts: [AccountRef] = []
    /// payeeKey → categoryId（从历史确认里学出来的）
    var merchantRules: [String: UUID] = [:]
    var lastAccountId: UUID?
    var lastCategoryId: UUID?

    func category(named name: String, kind: CategoryKind) -> CategoryRef? {
        categories.first { $0.kind == kind && $0.name == name }
    }

    func category(id: UUID) -> CategoryRef? {
        categories.first { $0.id == id }
    }

    func account(id: UUID) -> AccountRef? {
        accounts.first { $0.id == id }
    }

    static func load(
        context: ModelContext,
        bookId: UUID?,
        lastAccountId: UUID? = nil,
        lastCategoryId: UUID? = nil
    ) -> CaptureCatalog {
        let allCategories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let allAccounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let allRules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        var catalog = make(
            categories: allCategories,
            accounts: allAccounts,
            rules: allRules,
            bookId: bookId
        )
        catalog.lastAccountId = lastAccountId
        catalog.lastCategoryId = lastCategoryId
        return catalog
    }

    static func make(
        categories: [Category],
        accounts: [Account],
        rules: [MerchantRule] = [],
        bookId: UUID? = nil
    ) -> CaptureCatalog {
        let inBook: (UUID) -> Bool = { id in bookId == nil || id == bookId }
        var catalog = CaptureCatalog()
        catalog.categories = categories
            .filter { $0.deletedAt == nil && !$0.isArchived && inBook($0.bookId) }
            .map { CategoryRef(id: $0.id, name: $0.name, kind: $0.kind) }
        catalog.accounts = accounts
            .filter { $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && inBook($0.bookId) }
            .sorted { $0.sortOrder < $1.sortOrder }
            .map {
                AccountRef(
                    id: $0.id,
                    name: $0.name,
                    bankId: $0.bankId,
                    cardTail: $0.cardTail,
                    type: $0.type
                )
            }
        var ruleMap: [String: UUID] = [:]
        for rule in rules where rule.deletedAt == nil {
            // 账本隔离：显式归属其它账本的规则一律跳过；旧版 bookId=nil 规则仍须分类落在当前账本。
            if let bookId, let ruleBookId = rule.bookId, ruleBookId != bookId { continue }
            guard catalog.category(id: rule.categoryId) != nil else { continue }
            ruleMap[rule.payeeKey] = rule.categoryId
        }
        catalog.merchantRules = ruleMap
        return catalog
    }
}

// MARK: - 中文记账词法解析器

/// 把一句中文记账话术（语音转写 / 快捷指令 / 一句话输入）解析成 CaptureDraft。
///
/// 三条原则：
/// 1. 金额优先看「实付 / 实际 / 合计 / 块 / 元」，排除「原价 / 优惠 / 满减 / 余额 / 额度」；
/// 2. 改口（「不对是 32」「改成 32」「不是 38」）只作用于金额，日期 / 商家仍从原句取；
/// 3. 每个字段都有独立置信度，确认卡据此决定把焦点落在哪儿。
struct TextDraftParser: DraftParser {
    var catalog: CaptureCatalog
    var source: CaptureSource = .voice
    var now: Date = Date()
    var calendar: Calendar = AppCalendar.gregorian

    init(
        catalog: CaptureCatalog = CaptureCatalog(),
        source: CaptureSource = .voice,
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian
    ) {
        self.catalog = catalog
        self.source = source
        self.now = now
        self.calendar = calendar
    }

    func parse(_ text: String) -> CaptureDraft {
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var draft = CaptureDraft(
            amountMinor: nil,
            type: .expense,
            payee: nil,
            occurredAt: nil,
            categoryId: nil,
            accountId: nil,
            note: nil,
            source: source,
            confidence: FieldConfidences(),
            rawText: original,
            warnings: [],
            createdAt: now
        )
        guard !original.isEmpty else {
            draft.warnings.append("没有听到内容，再说一次或改用键盘输入。")
            return draft
        }

        let normalized = Self.normalize(original)
        let working = Self.workingText(normalized)

        // 1. 日期（从原句取，改口只改金额）
        let date = Self.extractDate(in: normalized, now: now, calendar: calendar)
        if let value = date.date {
            draft.occurredAt = value
            draft.confidence.date = date.confidence
        }

        // 2. 收支方向
        if Self.containsAny(normalized, keywords: Self.incomeKeywords) {
            draft.type = .income
        }
        // 退款/退货：方向按收入，但写入时挂到原支出上冲减，不计入普通收入。
        if draft.type == .income && Self.containsAny(normalized, keywords: ["退款", "退回", "退货", "退货款"]) {
            draft.isRefund = true
        }

        // 3. 金额（从改口后的文本取）
        let amount = Self.extractAmount(in: working)
        draft.amountMinor = amount.minor
        draft.confidence.amount = amount.confidence
        draft.warnings.append(contentsOf: amount.warnings)
        if amount.minor == nil {
            draft.warnings.append("没听出金额，请补充。")
        }

        // 4. 商家
        let payee = Self.extractPayee(in: normalized)
        draft.payee = payee.name
        draft.confidence.payee = payee.confidence

        // 5. 账户
        let account = Self.extractAccount(
            in: normalized,
            accounts: catalog.accounts,
            fallbackId: catalog.lastAccountId ?? catalog.accounts.first?.id
        )
        draft.accountId = account.id
        draft.confidence.account = account.confidence

        // 6. 分类：已学商家规则 > 关键词 > 上次分类（仅兜底，不视为推断）
        let category = Self.resolveCategory(
            text: normalized,
            type: draft.type,
            payee: draft.payee,
            catalog: catalog,
            fallbackId: catalog.lastCategoryId
        )
        draft.categoryId = category.id
        draft.confidence.category = category.confidence

        // 7. 备注：「备注：xxx」
        if let note = Self.extractNote(in: normalized) {
            draft.note = note
        }

        return draft
    }

    // MARK: - 公开工具（测试用）

    /// 全角数字 / 标点归一
    static func normalize(_ text: String) -> String {
        let map: [Character: Character] = [
            "０": "0", "１": "1", "２": "2", "３": "3", "４": "4",
            "５": "5", "６": "6", "７": "7", "８": "8", "９": "9",
            "．": ".", "，": ",", "：": ":", "；": ";", "（": "(",
            "）": ")", "－": "-", "＋": "+", "￥": "¥", "　": " "
        ]
        return String(text.map { map[$0] ?? $0 })
    }

    /// 改口：只保留最后一次修正后的金额文本。
    ///
    /// 「午饭 38 不对是 32」→「32」；「不是 38 是 32」→「32」；「38 不是 32」→「38」。
    static func workingText(_ raw: String) -> String {
        var text = raw
        let markers = ["不对是", "不对，是", "不对,是", "不对 ", "不对", "改成", "改为", "应该是", "说错了"]
        for marker in markers {
            if let range = text.range(of: marker, options: .backwards) {
                let tail = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty {
                    text = tail
                    break
                }
            }
        }
        if let range = text.range(of: "不是") {
            let head = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let shi = tail.range(of: "是") {
                // 「不是 38 是 32」：取「是」后面的数
                let after = String(tail[shi.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                text = after.isEmpty ? head : after
            } else if !head.isEmpty {
                // 「午饭 38 不是 32」：否定后面的数，保留前面的
                if let shi = head.range(of: "是", options: .backwards) {
                    text = String(head[shi.upperBound...])
                } else {
                    text = head
                }
            }
        }
        return text
    }

    /// 中文数字 → 整数（统一委托 SpokenAmountParser，支持口语省略尾零：三千二=3200、一万二=12000）。
    static func chineseNumber(_ raw: String) -> Int64? {
        SpokenAmountParser.parseChineseInteger(raw)
    }

    // MARK: - 关键词表

    static let incomeKeywords: [String] = [
        "工资", "奖金", "年终奖", "绩效", "收入", "到账", "进账", "报销到账", "报销打款",
        "收款", "分红", "利息", "退款", "退回", "收到", "赚了", "卖了", "外快", "兼职收入", "收红包", "压岁钱"
    ]

    private struct Rule {
        let target: String
        let keywords: [String]
    }

    private static let expenseRules: [Rule] = [
        Rule(target: "餐饮", keywords: [
            "午饭", "午餐", "晚饭", "晚餐", "早饭", "早餐", "夜宵", "宵夜", "外卖", "咖啡", "奶茶",
            "火锅", "烧烤", "麻辣烫", "拉面", "面馆", "煎饼", "包子", "快餐", "聚餐", "请客",
            "吃饭", "喝咖啡", "水果茶", "拿铁", "美式", "甜点", "蛋糕", "面包", "寿司", "烤肉",
            "星巴克", "瑞幸", "库迪", "麦当劳", "肯德基", "海底捞", "西贝", "老乡鸡", "真功夫",
            "沙县小吃", "杨国福", "张亮麻辣烫", "蜜雪冰城", "茶百道", "古茗", "沪上阿姨", "喜茶",
            "奈雪的茶", "霸王茶姬", "一点点", "书亦烧仙草", "美团外卖", "饿了么", "饭", "餐", "吃", "喝",
            // v13：买菜 / 生鲜归 餐饮
            "买菜", "菜市场", "生鲜", "水果", "菜篮子", "农贸"
        ]),
        // v13 分类名（必须与 SeedData 当前一级分类一致，否则解析出的 target 在 catalog 里找不到）
        Rule(target: "日用", keywords: [
            "超市", "便利店", "盒马", "永辉", "沃尔玛", "山姆",
            "纸巾", "洗衣液", "洗发水", "牙膏", "日用品", "五金", "快递代收"
        ]),
        Rule(target: "服饰鞋包", keywords: [
            "衣服", "服饰", "裤子", "鞋子", "买鞋", "运动鞋", "化妆品", "护肤", "口红", "美妆", "面膜",
            "优衣库", "屈臣氏", "无印良品", "名创优品"
        ]),
        Rule(target: "交通", keywords: [
            "打车", "滴滴", "高德打车", "出租车", "网约车", "地铁", "公交", "共享单车", "哈啰",
            "加油", "中石化", "中石油", "停车", "停车费", "高速费", "过路费", "ETC", "高铁", "火车票", "船票", "渡轮"
        ]),
        // v13：水 / 电 / 燃气拆开，必须排在「居住」之前
        Rule(target: "水费", keywords: ["水费", "自来水", "水业", "供水"]),
        Rule(target: "电费", keywords: ["电费", "国家电网", "国网", "网上国网", "电网"]),
        Rule(target: "燃气费", keywords: ["燃气费", "燃气", "天然气", "煤气"]),
        Rule(target: "居住", keywords: [
            "房租", "租金", "物业费", "物业", "房东", "水电房租",
            "暖气费", "取暖", "装修", "家具", "家电", "维修", "窗帘", "油漆", "灯具"
        ]),
        Rule(target: "通讯", keywords: ["话费", "流量", "宽带", "手机充值", "中国移动", "中国联通", "中国电信"]),
        Rule(target: "购物", keywords: ["淘宝", "天猫", "京东", "拼多多", "得物", "小红书", "抖音", "宜家"]),
        // v13：娱乐与运动拆开（「运动鞋」已由前面的 服饰鞋包 规则接住）
        Rule(target: "娱乐", keywords: [
            "电影", "电影票", "影院", "游戏", "KTV", "演出", "剧本杀", "桌游", "Steam", "演唱会", "网吧"
        ]),
        Rule(target: "运动", keywords: [
            "健身", "健身房", "游泳", "羽毛球", "篮球", "足球", "网球", "瑜伽", "私教", "球馆", "球场", "跑步", "骑行", "马拉松"
        ]),
        Rule(target: "医疗", keywords: ["医院", "挂号", "药店", "买药", "体检", "看病", "牙科", "诊所", "疫苗"]),
        Rule(target: "教育", keywords: ["学费", "培训", "课程", "网课", "买书", "图书", "教材", "考试费"]),
        Rule(target: "人情往来", keywords: ["红包", "礼金", "份子钱", "份子", "礼物", "送礼", "请客吃饭"]),
        Rule(target: "旅行", keywords: [
            "机票", "酒店", "民宿", "门票", "景区", "旅行", "旅游", "携程", "去哪儿", "12306",
            "亚朵", "全季", "汉庭", "如家", "住店"
        ]),
        Rule(target: "数码", keywords: ["手机", "电脑", "笔记本", "平板", "耳机", "相机", "键盘", "显示器", "充电器", "充电宝", "小米", "华为", "苹果"]),
        Rule(target: "宠物", keywords: ["猫粮", "狗粮", "宠物", "猫砂", "驱虫"]),
        Rule(target: "母婴", keywords: ["奶粉", "尿布", "尿不湿", "婴儿", "童装"]),
        Rule(target: "保险", keywords: ["保险", "保费", "车险", "意外险"]),
        Rule(target: "金融", keywords: ["手续费", "年费", "罚息", "滞纳金", "利息支出", "转账手续费"]),
        Rule(target: "生活服务", keywords: ["理发", "洗头", "洗衣", "干洗", "快递", "顺丰", "菜鸟", "丰巢", "家政", "保洁", "开锁", "修鞋"]),
        Rule(target: "软件订阅", keywords: ["会员", "订阅", "爱奇艺", "腾讯视频", "网易云音乐", "QQ音乐", "哔哩哔哩", "B站", "优酷", "云服务", "服务器", "域名", "会员费", "DeepSeek", "API", "自签证书"]),
        Rule(target: "闲置", keywords: ["闲鱼", "二手", "转转"]),
        Rule(target: "报销", keywords: ["报销"]),
        Rule(target: "转账", keywords: ["还款", "提现", "转账"])
    ]

    private static let incomeRules: [Rule] = [
        Rule(target: "工资", keywords: ["工资", "发薪", "薪水"]),
        Rule(target: "奖金", keywords: ["奖金", "年终奖", "绩效", "提成"]),
        Rule(target: "兼职", keywords: ["兼职", "外快", "私活"]),
        Rule(target: "投资收益", keywords: ["分红", "利息", "理财", "基金", "收益", "股息"]),
        Rule(target: "报销收入", keywords: ["报销到账", "报销打款", "报销", "报销款"]),
        Rule(target: "退款", keywords: ["退款", "退回", "退货款"]),
        Rule(target: "租金收入", keywords: ["租金收入", "房租收入", "收租"]),
        Rule(target: "红包收入", keywords: ["收红包", "红包收入", "压岁钱"]),
        Rule(target: "闲置收入", keywords: ["卖闲置", "闲鱼卖出", "卖了"]),
        Rule(target: "转账收入", keywords: ["转账收入", "收款", "转入", "打款"])
    ]

    private static let merchantAliases: [(keyword: String, name: String)] = {
        let raw: [(String, String)] = [
            ("星巴克", "星巴克"), ("瑞幸咖啡", "瑞幸"), ("瑞幸", "瑞幸"), ("库迪咖啡", "库迪"),
            ("库迪", "库迪"), ("美团外卖", "美团"), ("美团", "美团"), ("饿了么", "饿了么"),
            ("滴滴出行", "滴滴"), ("滴滴", "滴滴"), ("高德打车", "高德打车"), ("海底捞", "海底捞"),
            ("麦当劳", "麦当劳"), ("肯德基", "肯德基"), ("西贝", "西贝"), ("老乡鸡", "老乡鸡"),
            ("真功夫", "真功夫"), ("沙县小吃", "沙县小吃"), ("杨国福", "杨国福"), ("张亮麻辣烫", "张亮麻辣烫"),
            ("蜜雪冰城", "蜜雪冰城"), ("茶百道", "茶百道"), ("古茗", "古茗"), ("沪上阿姨", "沪上阿姨"),
            ("喜茶", "喜茶"), ("奈雪的茶", "奈雪"), ("奈雪", "奈雪"), ("霸王茶姬", "霸王茶姬"),
            ("一点点", "一点点"), ("书亦烧仙草", "书亦烧仙草"),
            ("盒马鲜生", "盒马"), ("盒马", "盒马"), ("山姆会员店", "山姆"), ("山姆", "山姆"),
            ("永辉超市", "永辉"), ("永辉", "永辉"), ("沃尔玛", "沃尔玛"), ("屈臣氏", "屈臣氏"),
            ("名创优品", "名创优品"), ("优衣库", "优衣库"), ("无印良品", "无印良品"), ("宜家", "宜家"),
            ("淘宝", "淘宝"), ("天猫", "天猫"), ("京东", "京东"), ("拼多多", "拼多多"),
            ("得物", "得物"), ("闲鱼", "闲鱼"), ("小红书", "小红书"), ("抖音", "抖音"),
            ("携程", "携程"), ("去哪儿", "去哪儿"), ("铁路12306", "12306"), ("12306", "12306"),
            ("亚朵", "亚朵"), ("全季", "全季"), ("汉庭", "汉庭"), ("如家", "如家"),
            ("中石化", "中石化"), ("中石油", "中石油"), ("国家电网", "国家电网"),
            ("中国移动", "中国移动"), ("中国联通", "中国联通"), ("中国电信", "中国电信"),
            ("顺丰", "顺丰"), ("菜鸟驿站", "菜鸟驿站"), ("菜鸟", "菜鸟"), ("丰巢", "丰巢"),
            ("爱奇艺", "爱奇艺"), ("腾讯视频", "腾讯视频"), ("网易云音乐", "网易云音乐"),
            ("QQ音乐", "QQ音乐"), ("哔哩哔哩", "哔哩哔哩"), ("B站", "哔哩哔哩"), ("优酷", "优酷"),
            ("小米之家", "小米"), ("小米", "小米"), ("华为", "华为"), ("苹果", "苹果"), ("优衣库", "优衣库")
        ]
        return raw.sorted { $0.0.count > $1.0.count }
    }()

    private static let bankAliases: [(keyword: String, bankId: String)] = [
        ("招商银行", "cmb"), ("招行", "cmb"), ("工商银行", "icbc"), ("工行", "icbc"),
        ("建设银行", "ccb"), ("建行", "ccb"), ("农业银行", "abc"), ("农行", "abc"),
        ("中国银行", "boc"), ("中行", "boc"), ("交通银行", "bocom"), ("交行", "bocom"),
        ("邮储银行", "psbc"), ("邮储", "psbc"), ("中信银行", "citic"), ("中信", "citic"),
        ("浦发银行", "spdb"), ("浦发", "spdb"), ("民生银行", "cmbc"), ("民生", "cmbc"),
        ("兴业银行", "cib"), ("兴业", "cib"), ("光大银行", "ceb"), ("光大", "ceb"),
        ("华夏银行", "hxb"), ("广发银行", "cgb"), ("广发", "cgb"), ("平安银行", "pab"),
        ("支付宝", "alipay"), ("微信支付", "wechat"), ("微信", "wechat"), ("零钱通", "lqt"),
        ("余额宝", "yeb"), ("花呗", "huabei"), ("借呗", "jiebei"), ("京东白条", "jdbt"),
        ("抖音月付", "douyin"), ("云闪付", "unionpay"), ("现金", "cash")
    ]

    // MARK: - 日期

    private struct DateResult {
        let date: Date?
        let confidence: Double
    }

    static func extractDate(in text: String, now: Date, calendar: Calendar) -> (date: Date?, confidence: Double) {
        let hourHint = timeOfDayHour(in: text)
        let today = calendar.startOfDay(for: now)

        func makeDate(year: Int, month: Int, day: Int) -> Date? {
            var comps = DateComponents()
            comps.year = year
            comps.month = month
            comps.day = day
            guard let base = calendar.date(from: comps) else { return nil }
            let back = calendar.dateComponents([.year, .month, .day], from: base)
            guard back.year == year, back.month == month, back.day == day else { return nil }
            if let hourHint {
                return calendar.date(bySettingHour: hourHint, minute: 0, second: 0, of: base)
            }
            return base
        }

        // 1) yyyy-MM-dd / yyyy/M/d / yyyy年M月d日
        let full = matches(#"(\d{4})\s*[-/年]\s*(\d{1,2})\s*[-/月]\s*(\d{1,2})\s*[日号]?"#, in: text)
        if let m = full.first,
           let y = Int(group(m, 1, in: text) ?? ""),
           let mo = Int(group(m, 2, in: text) ?? ""),
           let d = Int(group(m, 3, in: text) ?? ""),
           let date = makeDate(year: y, month: mo, day: d) {
            return (date, 0.95)
        }

        // 2) M月d日 / M月d号
        let monthDay = matches(#"(?<!\d)(\d{1,2})\s*月\s*(\d{1,2})\s*[日号]?"#, in: text)
        if let m = monthDay.first,
           let mo = Int(group(m, 1, in: text) ?? ""),
           let d = Int(group(m, 2, in: text) ?? "") {
            let currentYear = calendar.component(.year, from: now)
            var date = makeDate(year: currentYear, month: mo, day: d)
            if let candidate = date, candidate > now.addingTimeInterval(86400) {
                date = makeDate(year: currentYear - 1, month: mo, day: d)
            }
            if let date { return (date, 0.92) }
        }

        // 3) 昨天 / 前天 / 大前天 / 今天（兼容明天 / 后天）
        let relatives: [(word: String, offset: Int, confidence: Double)] = [
            ("大前天", -3, 0.95), ("前天", -2, 0.95), ("昨天", -1, 0.95), ("昨日", -1, 0.95),
            ("今天", 0, 0.95), ("今日", 0, 0.95), ("明天", 1, 0.9), ("后天", 2, 0.9)
        ]
        for item in relatives where text.contains(item.word) {
            let base = calendar.date(byAdding: .day, value: item.offset, to: now) ?? now
            return (applyHour(hourHint, to: base, calendar: calendar), item.confidence)
        }

        // 4) N 天前
        if let m = matches(#"(?<!\d)(\d{1,3})\s*天前"#, in: text).first,
           let days = Int(group(m, 1, in: text) ?? "") {
            let base = calendar.date(byAdding: .day, value: -days, to: now) ?? now
            return (applyHour(hourHint, to: base, calendar: calendar), 0.9)
        }

        // 5) 周X / 星期X / 礼拜X（可带 上 / 下 / 这 / 本）
        if let m = matches(#"(上|下|这|本)?\s*(?:周|星期|礼拜)\s*([一二三四五六日天1-7])"#, in: text).first,
           let dayChar = group(m, 2, in: text) {
            let prefix = group(m, 1, in: text) ?? ""
            let offsets: [String: Int] = [
                "一": 0, "二": 1, "三": 2, "四": 3, "五": 4, "六": 5, "日": 6, "天": 6,
                "1": 0, "2": 1, "3": 2, "4": 3, "5": 4, "6": 5, "7": 6
            ]
            if let offset = offsets[dayChar] {
                let weekday = calendar.component(.weekday, from: today) // 1=Sun ... 7=Sat
                let fromMonday = (weekday + 5) % 7
                guard let monday = calendar.date(byAdding: .day, value: -fromMonday, to: today) else { return (nil, 0) }
                var delta = offset
                if prefix == "上" {
                    delta -= 7
                } else if prefix == "下" {
                    delta += 7
                } else if prefix.isEmpty {
                    // 不带前缀：取最近一次；本周还没到的日子（明天以后）归到上周，避免把未来记成已发生
                    if let candidate = calendar.date(byAdding: .day, value: offset, to: monday), candidate > today {
                        delta -= 7
                    }
                }
                let base = calendar.date(byAdding: .day, value: delta, to: monday) ?? today
                return (applyHour(hourHint, to: base, calendar: calendar), (prefix == "上" || prefix == "下") ? 0.93 : 0.88)
            }
        }

        // 6) N号 / N日
        if let m = matches(#"(?<![\d月])(\d{1,2})\s*[号日]"#, in: text).first,
           let day = Int(group(m, 1, in: text) ?? ""), (1...31).contains(day) {
            let y = calendar.component(.year, from: now)
            let mo = calendar.component(.month, from: now)
            var date = makeDate(year: y, month: mo, day: day)
            if let candidate = date, candidate > now.addingTimeInterval(86400) {
                let previous = calendar.date(byAdding: .month, value: -1, to: today) ?? today
                let pm = calendar.component(.month, from: previous)
                let py = calendar.component(.year, from: previous)
                date = makeDate(year: py, month: pm, day: day)
            }
            if let date { return (date, 0.86) }
        }

        return (nil, 0)
    }

    private static func applyHour(_ hour: Int?, to date: Date, calendar: Calendar) -> Date {
        guard let hour else { return date }
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: date) ?? date
    }

    private static func timeOfDayHour(in text: String) -> Int? {
        let table: [(String, Int)] = [
            ("凌晨", 5), ("早上", 8), ("早晨", 8), ("上午", 9), ("中午", 12),
            ("下午", 15), ("傍晚", 18), ("晚上", 19), ("夜里", 22), ("半夜", 23)
        ]
        for (word, hour) in table where text.contains(word) { return hour }
        if let m = matches(#"(?<!\d)(\d{1,2})\s*点"#, in: text).first,
           let hour = Int(group(m, 1, in: text) ?? ""), (1...23).contains(hour) {
            return hour
        }
        return nil
    }

    // MARK: - 金额

    private struct AmountCandidate {
        var minor: Int64
        var score: Double
        var strong: Bool
        var wasChinese: Bool
        var negative: Bool
        var raw: String
    }

    private struct AmountResult {
        var minor: Int64?
        var confidence: Double
        var warnings: [String]
    }

    static func extractAmount(in text: String) -> (minor: Int64?, confidence: Double, warnings: [String]) {
        let result = extractAmountInternal(in: text)
        return (result.minor, result.confidence, result.warnings)
    }

    private static func extractAmountInternal(in text: String) -> AmountResult {
        let masked = maskNonAmountNumbers(text)
        var candidates: [AmountCandidate] = []
        var strongRanges: [Range<String.Index>] = []

        // 1) ¥ / ￥ 前缀
        for m in matches(#"[¥]\s*(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d{1,2}))?"#, in: masked) {
            guard let range = Range(m.range, in: masked),
                  let whole = group(m, 1, in: masked),
                  let minor = arabicMinor(whole: whole, frac: group(m, 2, in: masked)) else { continue }
            let ctx = context(for: range, in: masked)
            candidates.append(.init(minor: minor, score: 4.0 + ctx.bonus - ctx.penalty, strong: true, wasChinese: false, negative: ctx.negative, raw: String(masked[range])))
            strongRanges.append(range)
        }

        // 2) 阿拉伯数字 + 块 / 元（可带 毛 / 角 / 分；「32块5」按 5 角理解，「32块5分」按 5 分）
        for m in matches(#"(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d{1,2}))?\s*(?:块钱|块|元|圆)(?:\s*(\d)\s*[毛角]|\s*(\d)\s*分|\s*(\d)(?!\d))?"#, in: masked) {
            guard let range = Range(m.range, in: masked) else { continue }
            if overlaps(range, strongRanges) { continue }
            guard let wholeText = group(m, 1, in: masked) else { continue }
            let frac = group(m, 2, in: masked)
            var minor: Int64?
            if let frac {
                minor = arabicMinor(whole: wholeText, frac: frac)
            } else if let jiao = group(m, 3, in: masked) ?? group(m, 5, in: masked),
                      let j = Int64(jiao),
                      let base = arabicWhole(wholeText) {
                let (scaled, overflow) = base.multipliedReportingOverflow(by: 100)
                minor = overflow ? nil : scaled + j * 10
            } else if let fen = group(m, 4, in: masked), let f = Int64(fen),
                      let base = arabicWhole(wholeText) {
                let (scaled, overflow) = base.multipliedReportingOverflow(by: 100)
                minor = overflow ? nil : scaled + f
            } else if let base = arabicWhole(wholeText) {
                let (scaled, overflow) = base.multipliedReportingOverflow(by: 100)
                minor = overflow ? nil : scaled
            }
            guard let minor else { continue }
            let ctx = context(for: range, in: masked)
            candidates.append(.init(minor: minor, score: 3.0 + ctx.bonus - ctx.penalty, strong: true, wasChinese: false, negative: ctx.negative, raw: String(masked[range])))
            strongRanges.append(range)
        }

        // 2.5) 中文口语块/元补充（先于原规则 3 占位，避免「三块五」被拆成「三块」+ 残余「五」）：
        // 毛后裸分（两块五毛八=258）、零后分（三十块零五=3005）、块后裸角（三块五=350）
        let chineseJiaoFenExtras: [(pattern: String, kind: Int)] = [
            (#"([零〇一二两三四五六七八九十百千万亿]+)\s*(?:块钱|块|元|圆)\s*([零〇一二两三四五六七八九])\s*[毛角]\s*([零〇一二两三四五六七八九])(?!\s*分)"#, 0),
            (#"([零〇一二两三四五六七八九十百千万亿]+)\s*(?:块钱|块|元|圆)\s*零\s*([零〇一二两三四五六七八九])(?:\s*分)?(?![零〇一二两三四五六七八九\d])"#, 1),
            (#"([零〇一二两三四五六七八九十百千万亿]+)\s*(?:块钱|块|元|圆)\s*([零〇一二两三四五六七八九])(?!\s*[毛角分零〇一二两三四五六七八九十百千万亿\d个人天次件个])"#, 2)
        ]
        for extra in chineseJiaoFenExtras {
            for m in matches(extra.pattern, in: masked) {
                guard let range = Range(m.range, in: masked),
                      !overlaps(range, strongRanges),
                      let wholeText = group(m, 1, in: masked),
                      let whole = chineseNumber(wholeText), whole >= 0 else { continue }
                let (baseMinor, baseOverflow) = whole.multipliedReportingOverflow(by: 100)
                guard !baseOverflow else { continue }
                let offsetMinor: Int64
                if extra.kind == 0 {
                    guard let jiaoText = group(m, 2, in: masked), let j = chineseSingleDigit(jiaoText),
                          let fenText = group(m, 3, in: masked), let f = chineseSingleDigit(fenText) else { continue }
                    offsetMinor = Int64(j) * 10 + Int64(f)
                } else if extra.kind == 1 {
                    guard let fenText = group(m, 2, in: masked), let f = chineseSingleDigit(fenText) else { continue }
                    offsetMinor = Int64(f)
                } else {
                    guard let jiaoText = group(m, 2, in: masked), let j = chineseSingleDigit(jiaoText) else { continue }
                    offsetMinor = Int64(j) * 10
                }
                let (minor, addOverflow) = baseMinor.addingReportingOverflow(offsetMinor)
                guard !addOverflow else { continue }
                let ctx = context(for: range, in: masked)
                candidates.append(.init(minor: minor, score: 3.0 + ctx.bonus - ctx.penalty, strong: true, wasChinese: true, negative: ctx.negative, raw: String(masked[range])))
                strongRanges.append(range)
            }
        }

        // 3) 中文数字 + 块 / 元（可带 毛 / 角 / 分；支持「亿」）
        for m in matches(#"([零〇一二两三四五六七八九十百千万亿]+)\s*(?:块钱|块|元)\s*(?:([零一二三四五六七八九])\s*[毛角])?(?:\s*([零一二三四五六七八九])\s*分)?"#, in: masked) {
            guard let range = Range(m.range, in: masked) else { continue }
            if overlaps(range, strongRanges) { continue }
            guard let wholeText = group(m, 1, in: masked),
                  let whole = chineseNumber(wholeText) else { continue }
            let (scaled, overflow) = whole.multipliedReportingOverflow(by: 100)
            guard !overflow else { continue }
            var minor = scaled
            if let jiaoText = group(m, 2, in: masked), let j = chineseSingleDigit(jiaoText) {
                minor += Int64(j) * 10
            }
            if let fenText = group(m, 3, in: masked), let f = chineseSingleDigit(fenText) {
                minor += Int64(f)
            }
            let ctx = context(for: range, in: masked)
            candidates.append(.init(minor: minor, score: 2.8 + ctx.bonus - ctx.penalty, strong: true, wasChinese: true, negative: ctx.negative, raw: String(masked[range])))
            strongRanges.append(range)
        }

        // 4) 中文「N毛 / N角」单独出现
        for m in matches(#"([一二两三四五六七八九十百]+)\s*[毛角]"#, in: masked) {
            guard let range = Range(m.range, in: masked) else { continue }
            if overlaps(range, strongRanges) { continue }
            guard let textPart = group(m, 1, in: masked), let n = chineseNumber(textPart) else { continue }
            let (minor, overflow) = n.multipliedReportingOverflow(by: 10)
            guard !overflow, minor > 0 else { continue }
            let ctx = context(for: range, in: masked)
            candidates.append(.init(minor: minor, score: 2.2 + ctx.bonus - ctx.penalty, strong: true, wasChinese: true, negative: ctx.negative, raw: String(masked[range])))
            strongRanges.append(range)
        }

        // 5) 纯数字（先遮掉已识别的强候选）
        var residual = masked
        for range in strongRanges.sorted(by: { $0.lowerBound > $1.lowerBound }) {
            residual.replaceSubrange(range, with: String(repeating: " ", count: residual.distance(from: range.lowerBound, to: range.upperBound)))
        }
        for m in matches(#"(?<![\d.,])(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d{1,2}))?(?![\d.])"#, in: residual) {
            guard let range = Range(m.range, in: residual),
                  let whole = group(m, 1, in: residual),
                  let minor = arabicMinor(whole: whole, frac: group(m, 2, in: residual)),
                  minor > 0 else { continue }
            let ctx = context(for: range, in: residual)
            candidates.append(.init(minor: minor, score: 1.0 + ctx.bonus - ctx.penalty, strong: false, wasChinese: false, negative: ctx.negative, raw: String(residual[range])))
        }

        // 6) 纯中文数字（≥2 字，或包含十百千万亿）
        for m in matches(#"([零〇一二两三四五六七八九十百千万亿]{2,})"#, in: residual) {
            guard let range = Range(m.range, in: residual),
                  let part = group(m, 1, in: residual),
                  let minor = chineseNumber(part), minor > 0 else { continue }
            let (scaledMinor, overflow) = minor.multipliedReportingOverflow(by: 100)
            guard !overflow else { continue }
            let ctx = context(for: range, in: residual)
            candidates.append(.init(minor: scaledMinor, score: 0.8 + ctx.bonus - ctx.penalty, strong: false, wasChinese: true, negative: ctx.negative, raw: part))
        }

        guard !candidates.isEmpty else {
            return AmountResult(minor: nil, confidence: 0, warnings: [])
        }

        let sorted = candidates.sorted { $0.score > $1.score }
        guard let best = sorted.first else {
            return AmountResult(minor: nil, confidence: 0, warnings: [])
        }
        let rivals = sorted.dropFirst().filter { $0.minor != best.minor }
        let second = rivals.first
        let competing = second.map { best.score - $0.score < 1.0 } ?? false

        var warnings: [String] = []
        var confidence: Double
        if competing, let second {
            warnings.append("听到多个金额（\(Money.format(second.minor)) / \(Money.format(best.minor))），已选 \(Money.format(best.minor))，不对可以点金额修改。")
            confidence = best.strong ? 0.68 : 0.6
        } else if best.negative {
            warnings.append("只听到标价 / 优惠相关数字，可能是原价而不是实付，请核对。")
            confidence = 0.55
        } else if best.strong {
            confidence = 0.95
        } else if best.wasChinese {
            confidence = 0.85
        } else {
            confidence = 0.92
        }
        return AmountResult(minor: best.minor, confidence: confidence, warnings: warnings)
    }

    private static func context(for range: Range<String.Index>, in text: String) -> (bonus: Double, penalty: Double, negative: Bool) {
        let beforeStart = text.index(range.lowerBound, offsetBy: -12, limitedBy: text.startIndex) ?? text.startIndex
        let afterEnd = text.index(range.upperBound, offsetBy: 6, limitedBy: text.endIndex) ?? text.endIndex
        let before = String(text[beforeStart..<range.lowerBound])
        let after = String(text[range.upperBound..<afterEnd])
        let positive = ["实付", "实际", "合计", "一共", "总共", "共花", "花了", "付了", "付款", "支付", "消费", "用了", "充值", "交了", "买", "吃", "喝", "转了", "转给", "给了", "还了"]
        let negative = ["原价", "优惠", "立减", "满减", "折扣", "打折", "便宜", "省了", "节省", "券", "红包", "抵扣", "余额", "额度", "可用", "返现", "积分"]
        var bonus: Double = 0
        if positive.contains(where: { before.contains($0) }) { bonus = 2.0 }
        let window = before + after
        let hitNegative = negative.contains(where: { window.contains($0) })
        return (bonus, hitNegative ? 3.2 : 0, hitNegative)
    }

    private static func maskNonAmountNumbers(_ text: String) -> String {
        let patterns = [
            #"\d{4}\s*[-/年]\s*\d{1,2}\s*[-/月]\s*\d{1,2}\s*[日号]?"#,
            #"\d{1,2}\s*月\s*\d{1,2}\s*[日号]?"#,
            #"(?<![\d月])\d{1,2}\s*[号日]"#,
            #"(?:尾号|后四位|末四位|卡号|单号|订单号|编号)\s*:?\s*\d+"#,
            #"\d{1,2}\s*:\s*\d{2}"#,
            #"\d{1,2}\s*点"#,
            #"\d{1,3}\s*天前"#,
            #"\d{1,2}\s*个?\s*月"#
        ]
        var masked = text
        for pattern in patterns {
            for range in matchedRanges(pattern, in: masked).sorted(by: { $0.lowerBound > $1.lowerBound }) {
                let length = masked.distance(from: range.lowerBound, to: range.upperBound)
                masked.replaceSubrange(range, with: String(repeating: " ", count: length))
            }
        }
        return masked
    }

    private static func arabicWhole(_ text: String) -> Int64? {
        Int64(text.replacingOccurrences(of: ",", with: ""))
    }

    private static func arabicMinor(whole: String, frac: String?) -> Int64? {
        guard let yuan = arabicWhole(whole) else { return nil }
        var cents: Int64 = 0
        if let frac, !frac.isEmpty {
            let padded = frac.count == 1 ? frac + "0" : String(frac.prefix(2))
            guard let value = Int64(padded) else { return nil }
            cents = value
        }
        let (scaled, overflow) = yuan.multipliedReportingOverflow(by: 100)
        if overflow { return nil }
        let (total, overflow2) = scaled.addingReportingOverflow(cents)
        return overflow2 ? nil : total
    }

    private static func chineseSingleDigit(_ text: String) -> Int? {
        let map: [Character: Int] = ["零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        guard text.count == 1, let ch = text.first else { return nil }
        return map[ch]
    }

    // MARK: - 商家

    private struct PayeeResult {
        let name: String?
        let confidence: Double
    }

    static func extractPayee(in text: String) -> (name: String?, confidence: Double) {
        // 1) 商家词典（长词优先）
        for alias in merchantAliases where text.contains(alias.keyword) {
            return (alias.name, 0.95)
        }

        // 2) 「给妈妈转 500」「给老王发红包」
        if let m = matches(#"给\s*([\u4e00-\u9fa5A-Za-z]{1,6}?)\s*(?:转|发|充值|还)"#, in: text).first,
           let captured = group(m, 1, in: text) {
            let blocked = ["手机", "话费", "电费", "水费", "燃气", "交通卡", "公交卡", "饭卡", "自己", "家里"]
            if !blocked.contains(captured) && !blocked.contains(where: { captured.contains($0) }) {
                return (captured, 0.85)
            }
        }

        // 3) 残余词：去掉金额 / 日期词 / 分类关键词 / 支付方式 / 口头词后还剩 1–8 个字，视为小商户名
        var residual = text
        if let noteRange = residual.range(of: "备注") {
            residual = String(residual[..<noteRange.lowerBound])
        }
        let stripPatterns = [
            #"[¥]?\s*\d[\d,]*(?:\.\d+)?"#,
            #"[零〇一二两三四五六七八九十百千万]+\s*(?:块钱|块|元|毛|角)?"#
        ]
        for pattern in stripPatterns {
            for range in matchedRanges(pattern, in: residual).sorted(by: { $0.lowerBound > $1.lowerBound }) {
                let length = residual.distance(from: range.lowerBound, to: range.upperBound)
                residual.replaceSubrange(range, with: String(repeating: " ", count: length))
            }
        }
        let stopWords = dateWords + paymentWords + fillerWords + accountWords
            + Self.expenseRules.flatMap { $0.keywords.filter { $0.count >= 2 } }
            + Self.incomeRules.flatMap { $0.keywords.filter { $0.count >= 2 } }
            + incomeKeywords
        for word in stopWords.sorted(by: { $0.count > $1.count }) where residual.contains(word) {
            residual = residual.replacingOccurrences(of: word, with: " ")
        }
        let cleaned = residual
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .joined()
        if cleaned.count >= 1 && cleaned.count <= 8,
           cleaned.rangeOfCharacter(from: CharacterSet.letters.union(CharacterSet(charactersIn: "一二三四五六七八九十"))) != nil {
            return (cleaned, 0.7)
        }
        return (nil, 0)
    }

    private static let dateWords: [String] = [
        "大前天", "前天", "昨天", "昨日", "今天", "今日", "明天", "后天", "早上", "早晨", "上午", "中午", "下午",
        "傍晚", "晚上", "夜里", "半夜", "凌晨", "星期", "礼拜", "上周", "本周", "这周", "下周", "上周一",
        "上周二", "上周三", "上周四", "上周五", "上周六", "上周日", "上周天",
        "下周天", "下周日", "下周六", "下周五", "下周四", "下周三", "下周二", "下周一"
    ]
    private static let paymentWords: [String] = [
        "用", "刷", "走", "从", "通过", "扫", "付", "支付", "付款", "付了", "花了", "花", "消费", "买", "吃", "喝",
        "充值", "交", "还", "转", "转账", "给", "了", "的", "在", "和", "跟", "请", "一次", "一下", "笔", "大概",
        "差不多", "一共", "总共", "合计", "实付", "实际", "块钱", "块", "元", "毛", "角", "分", "钱", "只", "就", "才", "用了"
    ]
    private static let fillerWords: [String] = ["了一下", "一个", "一杯", "一份", "一顿", "一瓶", "一箱", "一包", "个", "杯", "份", "顿", "瓶", "箱", "包", "斤", "吧", "啊", "呢", "嗯", "哦"]
    private static let accountWords: [String] = bankAliases.flatMap { [$0.keyword] } + ["信用卡", "储蓄卡", "借记卡", "银行卡", "尾号", "后四位", "卡"]

    // MARK: - 账户

    private struct AccountResult {
        let id: UUID?
        let confidence: Double
    }

    static func extractAccount(
        in text: String,
        accounts: [CaptureCatalog.AccountRef],
        fallbackId: UUID?
    ) -> (id: UUID?, confidence: Double) {
        let result = extractAccountInternal(in: text, accounts: accounts, fallbackId: fallbackId)
        return (result.id, result.confidence)
    }

    private static func extractAccountInternal(
        in text: String,
        accounts: [CaptureCatalog.AccountRef],
        fallbackId: UUID?
    ) -> AccountResult {
        // 1) 尾号四位
        let tailPatterns = [
            #"(?:尾号|后四位|末四位|卡号|卡)\s*:?\s*(\d{4})(?!\d)"#,
            #"\*{2,}\s*(\d{4})(?!\d)"#,
            #"[(（]\s*(\d{4})\s*[)）]"#
        ]
        for pattern in tailPatterns {
            if let m = matches(pattern, in: text).first,
               let tail = group(m, 1, in: text),
               let account = accounts.first(where: { $0.cardTail == tail }) {
                return AccountResult(id: account.id, confidence: 0.95)
            }
        }

        // 2) 银行 / 平台 + 卡种
        let wantsCredit = text.contains("信用卡")
        var matchedBankId: String?
        for alias in bankAliases where text.contains(alias.keyword) {
            matchedBankId = alias.bankId
            break
        }
        if let bankId = matchedBankId {
            let sameBank = accounts.filter { $0.bankId == bankId }
            if let account = sameBank.first(where: { wantsCredit ? $0.type.isCreditLike : !$0.type.isCreditLike }) ?? sameBank.first {
                return AccountResult(id: account.id, confidence: 0.88)
            }
        }

        if wantsCredit, let account = accounts.first(where: { $0.type.isCreditLike }) {
            return AccountResult(id: account.id, confidence: 0.85)
        }
        if text.contains("储蓄卡") || text.contains("借记卡"), let account = accounts.first(where: { $0.type == .debit }) {
            return AccountResult(id: account.id, confidence: 0.84)
        }
        if text.contains("现金"), let account = accounts.first(where: { $0.type == .cash }) {
            return AccountResult(id: account.id, confidence: 0.86)
        }

        if let fallbackId, accounts.contains(where: { $0.id == fallbackId }) {
            return AccountResult(id: fallbackId, confidence: 0.5)
        }
        return AccountResult(id: accounts.first?.id, confidence: accounts.isEmpty ? 0 : 0.4)
    }

    // MARK: - 分类

    static func resolveCategory(
        text: String,
        type: TxnType,
        payee: String?,
        catalog: CaptureCatalog,
        fallbackId: UUID?
    ) -> (id: UUID?, confidence: Double) {
        let kind: CategoryKind = type == .income ? .income : .expense

        // 1) 已学商家规则
        if let payee, !payee.isEmpty {
            let key = MerchantRuleKey.normalize(payee)
            if let catId = catalog.merchantRules[key],
               let cat = catalog.category(id: catId), cat.kind == kind {
                return (catId, 0.93)
            }
        }

        // 2) 关键词：长词优先
        let rules = kind == .income ? incomeRules : expenseRules
        var bestKeyword: (target: String, length: Int)?
        for rule in rules {
            for keyword in rule.keywords where text.contains(keyword) {
                if bestKeyword == nil || keyword.count > bestKeyword!.length {
                    bestKeyword = (rule.target, keyword.count)
                }
            }
        }
        if let bestKeyword, let cat = catalog.category(named: bestKeyword.target, kind: kind) {
            return (cat.id, bestKeyword.length >= 2 ? 0.86 : 0.66)
        }

        // 3) 兜底：上次用过的分类（不代表推断成功，不会触发免确认）
        if let fallbackId, let cat = catalog.category(id: fallbackId), cat.kind == kind {
            return (fallbackId, 0.5)
        }
        return (nil, 0)
    }

    // MARK: - 备注

    static func extractNote(in text: String) -> String? {
        for marker in ["备注:", "备注：", "备注是", "备注 "] {
            if let range = text.range(of: marker) {
                let tail = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty { return String(tail.prefix(80)) }
            }
        }
        return nil
    }

    // MARK: - 小工具

    private static func containsAny(_ text: String, keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }

    private static func overlaps(_ range: Range<String.Index>, _ others: [Range<String.Index>]) -> Bool {
        others.contains { $0.overlaps(range) }
    }

    private static func matches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let full = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: full)
    }

    private static func matchedRanges(_ pattern: String, in text: String) -> [Range<String.Index>] {
        matches(pattern, in: text).compactMap { Range($0.range, in: text) }
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let nsRange = match.range(at: index)
        guard nsRange.location != NSNotFound, let range = Range(nsRange, in: text) else { return nil }
        return String(text[range])
    }
}
