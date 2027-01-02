import Foundation

// MARK: - 模式与纯枚举（零 SwiftData / SwiftUI 依赖）

/// 本地自然语言解析入口模式（用户拍板：三种模式严格隔离，绝不跨模式串类型）。
enum LocalParseMode: String, Equatable {
    /// 记一笔 / 语音记账：只产流水草稿 `LedgerItemDraft`。
    case ledgerEntry
    /// 账户批量建账：只产账户新建草稿 `AccountSetupDraft`（金额写入 `openingBalanceMinor`）。
    case accountSetup
    /// 账户批量校准：只产余额校准草稿 `AccountCalibrationDraft`（差额写 adjustment 语义）。
    case accountCalibration
}

/// 流水方向纯枚举（避免引用 import 了 SwiftData 的 `Txn.swift` 中的 `TxnType`）。
/// 注意：`.refund` 落库时对应 `TxnType.income` 并走退款关联流程，不是独立的 `TxnType`。
enum LedgerDirection: String, Equatable {
    case expense
    case income
    case transfer
    case refund
}

typealias LedgerItemDirection = LedgerDirection

/// 账户类型提示纯枚举（对应 AccountType 的子集语义，纯 Swift 字符串枚举）。
enum AccountKindHint: String, Equatable {
    case cash
    case debit
    case credit
    case ewallet
    case bnpl
    case prepaid
    case other
}

// MARK: - 草稿结构

/// 记一笔 / 语音记账草稿。**绝不包含账户期初或欠款字段**。
struct LedgerItemDraft: Equatable {
    /// 非负金额（分）；未识别到金额或识别为账户余额陈述（不应硬记为消费）时为 nil。
    var amountMinor: Int64? = nil
    var direction: LedgerDirection = .expense
    var payee: String? = nil
    var note: String? = nil
    var categoryNameHint: String? = nil
    var accountNameHint: String? = nil
    /// 识别出的日期（今天/昨天/前天/N天前/X月X日 等，按 startOfDay 对齐）；未提及日期时为 nil。
    var dateHint: Date? = nil
    /// 距今天数（昨天 = 1、前天 = 2、大前天 = 3、N天前 = N、今天 = 0）；未提及日期为 nil。
    var daysAgoHint: Int? = nil
    var confidence: Double = 0
    var warnings: [String] = []

    /// 方向原始字符串（expense/income/transfer/refund），便于 UI 展示或后续转换。
    var typeRaw: String { direction.rawValue }
}

/// 账户批量建账草稿。**绝不包含流水方向、分类或交易类型字段**。
struct AccountSetupDraft: Equatable {
    var suggestedName: String
    /// 话术中命中的银行/平台关键词原文（如「招行」「建设银行」「微信零钱」）。
    var bankKeyword: String? = nil
    /// 与 `BankPreset.id` 对齐的字符串 id（如 `cmb`、`ccb`、`wechat`），纯字符串不依赖 SwiftUI。
    var bankId: String? = nil
    var cardTail: String? = nil
    var accountKindHint: AccountKindHint
    /// 非负金额数值（分）：欠款时存欠款绝对值；普通资产负余额时 `isDebtBalance` 同样为 true。
    var balanceMinor: Int64 = 0
    /// 欠款/负债/负余额语义：「欠」「欠款」「负债」「待还」「已用额度」「透支」「负」→ true。
    var isDebtBalance: Bool = false
    var warnings: [String] = []
    /// 识别到的每月还款日（1–31，来自「1月8到期」「还款日8」等，未提及为 nil）；只给还款日时不瞎猜账单日。
    var dueDay: Int? = nil
    /// 识别到的每月账单日/出账日（1–31，仅明确提到「账单日/出账日」才填，未提及为 nil）。
    var billDay: Int? = nil
    /// 是否从话术中识别到了明确的余额/欠款目标（默认 true 兼容既有测试夹具；解析入口按实际命中填入，未识别余额时为 false）。
    var hasExplicitTarget: Bool = true

    /// 内部带符号期初余额（分）：资产为正、负债为负。
    /// 因 `balanceMinor` 恒 >= 0 且 <= Int64.max，`-balanceMinor` 不会触发 Int64.min 取负溢出。
    var openingBalanceMinor: Int64 {
        isDebtBalance ? -balanceMinor : balanceMinor
    }
}

/// 账户批量校准草稿。
///
/// 关键口径（务必阅读）：
/// `BalanceService` 第 51–52 行与第 132–133 行对 `.adjustment` 的处理是 `balance += txn.amountMinor`，
/// 因此写进 `Txn(type: .adjustment, amountMinor: ...)` 的 `amountMinor` 必须是**带符号差额**
/// `targetSignedBalanceMinor - currentSignedBalanceMinor`（正加负减），差额为 0 时不写流水。
/// **绝不能取 abs**：否则当当前余额高于目标余额时，调账会把余额继续往上加，越调越偏！
struct AccountCalibrationDraft: Equatable {
    /// 账户识别信息（名称、银行、卡尾、账户类型提示）。
    var setup: AccountSetupDraft
    /// 校准后应有的内部带符号余额（分）：资产余额为正或负、信用卡「欠X」= -X、「溢缴X」= +X、「透支X」= -X。
    var targetSignedBalanceMinor: Int64
    /// 当前内部带符号余额（分），未提供则为 nil。
    var currentSignedBalanceMinor: Int64? = nil
    /// 是否从话术中识别到了真实余额/欠款目标。若只提到「信用额度」，此值为 false，禁止按 0 校准。
    var hasExplicitTargetBalance: Bool = true
    var warnings: [String] = []

    var suggestedName: String { setup.suggestedName }
    var bankKeyword: String? { setup.bankKeyword }
    var bankId: String? { setup.bankId }
    var cardTail: String? { setup.cardTail }
    var accountKindHint: AccountKindHint { setup.accountKindHint }

    /// 直接传给 `Txn(type: .adjustment, amountMinor: ...)` 的**带符号**差额（分）。
    /// 等于 `target - current`（非零、非 abs）；差额为 0、缺少当前余额或缺少明确目标余额时为 nil。
    var adjustmentAmountMinor: Int64? {
        guard hasExplicitTargetBalance, let current = currentSignedBalanceMinor else { return nil }
        return LocalLanguageKernel.calibrationAdjustmentMinor(
            targetSignedMinor: targetSignedBalanceMinor,
            currentSignedMinor: current
        )
    }

    /// `adjustmentAmountMinor` 的带符号差额别名（同样是 `target - current`，绝不取绝对值）。
    var adjustmentDeltaMinor: Int64? { adjustmentAmountMinor }

    /// 仅供 UI 展示调整幅度大小使用的非负绝对值；**写库切勿用这个字段**，请用 `adjustmentAmountMinor`。
    var adjustmentMagnitudeMinor: Int64? {
        adjustmentAmountMinor.map { Money.absMinor($0) }
    }
}

/// 三种模式统一返回的枚举（各 case 只携带对应模式的草稿数组）。
enum LocalParseResult: Equatable {
    case ledgerItems([LedgerItemDraft])
    case accountSetup([AccountSetupDraft])
    case accountCalibration([AccountCalibrationDraft])

    var ledgerItems: [LedgerItemDraft]? {
        if case .ledgerItems(let items) = self { return items }
        return nil
    }

    var accountSetups: [AccountSetupDraft]? {
        if case .accountSetup(let items) = self { return items }
        return nil
    }

    var accountCalibrations: [AccountCalibrationDraft]? {
        if case .accountCalibration(let items) = self { return items }
        return nil
    }
}

/// 解析上下文（纯值类型，可注入时间、日历、候选分类名、已有账户名、当前余额，便于确定性单测）。
struct LocalParseContext: Equatable {
    var categoryNames: [String]
    var accountNames: [String]
    /// 可选：按卡尾 / 账户名 / bankKeyword / bankId 查找当前带符号余额的映射（校准模式使用）。
    var currentBalancesMinor: [String: Int64]
    /// 可选：单账户校准时直接给定当前内部带符号余额（分）。文本里明确说「当前余额X」时优先用文本值。
    var currentSignedBalanceMinor: Int64?
    var now: Date
    var calendar: Calendar

    init(
        categoryNames: [String] = [],
        accountNames: [String] = [],
        currentBalancesMinor: [String: Int64] = [:],
        currentSignedBalanceMinor: Int64? = nil,
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian
    ) {
        self.categoryNames = categoryNames
        self.accountNames = accountNames
        self.currentBalancesMinor = currentBalancesMinor
        self.currentSignedBalanceMinor = currentSignedBalanceMinor
        self.now = now
        self.calendar = calendar
    }
}

// MARK: - 内核入口

enum LocalLanguageKernel {
    // MARK: 切句

    /// 按自然口语停顿切分句子并去掉空段。
    ///
    /// - 分隔符：`，` `,` `。` `；` `;` `、` `然后` `接着` `还有` `另外` `再买` `又买了` 换行。
    /// - 保护规则：
    ///   1. 数字千分位逗号（`1,234.56` 中的 `,`）不切；
    ///   2. 小数点 `.` 不在分隔符里，绝不把 `32.5` 切碎；
    ///   3. `还有` 后紧跟数字/中文数字（如「微信零钱还有八百五」「卡里还有五百」）时，`还有` 是「余额还有」的一部分，
    ///      不作为切句符；`还有奶茶12` / `还有打车花了20` 则正常切分。
    /// - 基础二切分：`"午饭32块打车18块"` 这类无标点连说，在「金额A + 短事项名(1~12字) + 金额B」处切开，
    ///   遇到改口/优惠词（不对/不是/改/优惠等）不切开。
    static func splitUtterances(_ text: String) -> [String] {
        let chars = Array(text)
        let multiDelimiters = ["又买了", "然后", "接着", "另外", "再买"]
        let singleDelimiters: Set<Character> = ["，", ",", "。", "；", ";", "、", "\n", "\r"]

        var primary: [String] = []
        var buffer: [Character] = []

        func flush() {
            let raw = String(buffer)
            buffer.removeAll(keepingCapacity: true)
            let normalized = SpokenAmountParser.normalize(raw)
            if !normalized.isEmpty {
                primary.append(normalized)
            }
        }

        var i = 0
        while i < chars.count {
            let ch = chars[i]

            // 1) 千分位逗号保护：前面紧邻数字，后面紧跟恰好 3 位数字且第 4 个不是数字
            if ch == "," || ch == "，" {
                let prevIsDigit = i > 0 && isASCIIDigit(chars[i - 1])
                if prevIsDigit && i + 3 < chars.count
                    && isASCIIDigit(chars[i + 1]) && isASCIIDigit(chars[i + 2]) && isASCIIDigit(chars[i + 3])
                    && (i + 4 >= chars.count || !isASCIIDigit(chars[i + 4])) {
                    buffer.append(ch == "，" ? "," : ch)
                    i += 1
                    continue
                }
            }

            // 2) 多字分隔词（不含「还有」，「还有」单独按上下文判断）
            var matchedMulti: String? = nil
            for word in multiDelimiters {
                let wChars = Array(word)
                if i + wChars.count <= chars.count {
                    var equal = true
                    for k in 0..<wChars.count where chars[i + k] != wChars[k] {
                        equal = false
                        break
                    }
                    if equal {
                        matchedMulti = word
                        break
                    }
                }
            }
            if let word = matchedMulti {
                flush()
                i += word.count
                continue
            }

            // 3) 「还有」仅在后面不是紧邻金额数字时作分隔词
            if ch == "还", i + 1 < chars.count, chars[i + 1] == "有" {
                var j = i + 2
                while j < chars.count && chars[j].isWhitespace { j += 1 }
                let followedByAmount = (j < chars.count && isASCIIDigit(chars[j]))
                    || (j < chars.count && "零〇一二两三四五六七八九十百千万亿".contains(chars[j]))
                if !followedByAmount {
                    flush()
                    i += 2
                    continue
                }
            }

            // 4) 单字分隔符
            if singleDelimiters.contains(ch) {
                flush()
                i += 1
                continue
            }

            buffer.append(ch)
            i += 1
        }
        flush()

        var result: [String] = []
        for segment in primary {
            result.append(contentsOf: secondarySplitIfNeeded(segment))
        }
        return result
    }

    // MARK: 统一入口（严格按 mode 返回对应 case）

    static func parse(
        _ text: String,
        mode: LocalParseMode,
        context: LocalParseContext = LocalParseContext()
    ) -> LocalParseResult {
        switch mode {
        case .ledgerEntry:
            return .ledgerItems(parseLedgerEntries(text, context: context))
        case .accountSetup:
            return .accountSetup(parseAccountSetups(text, context: context))
        case .accountCalibration:
            return .accountCalibration(parseAccountCalibrations(text, context: context))
        }
    }

    // MARK: 三个显式入口

    /// `.ledgerEntry` 入口：只返回 `LedgerItemDraft`。
    static func parseLedgerEntries(
        _ text: String,
        context: LocalParseContext = LocalParseContext()
    ) -> [LedgerItemDraft] {
        let utterances = splitUtterances(text)
        var drafts: [LedgerItemDraft] = []
        for u in utterances {
            drafts.append(makeLedgerItem(from: u, context: context))
        }
        return drafts
    }

    /// `.accountSetup` 入口：只返回 `AccountSetupDraft`；非建账句（如「午饭花了32块」）返回空数组。
    static func parseAccountSetups(
        _ text: String,
        context: LocalParseContext = LocalParseContext()
    ) -> [AccountSetupDraft] {
        let utterances = accountUtterances(from: text)
        var drafts: [AccountSetupDraft] = []
        for u in utterances where isAccountStatement(u) {
            drafts.append(makeAccountSetup(from: u))
        }
        return drafts
    }

    /// `.accountCalibration` 入口：只返回 `AccountCalibrationDraft`。
    static func parseAccountCalibrations(
        _ text: String,
        context: LocalParseContext = LocalParseContext()
    ) -> [AccountCalibrationDraft] {
        let utterances = accountUtterances(from: text)
        var drafts: [AccountCalibrationDraft] = []
        for u in utterances where isAccountStatement(u) {
            drafts.append(makeAccountCalibration(from: u, context: context))
        }
        return drafts
    }

    /// 校准差额纯函数：返回应写入 `.adjustment` 流水 `amountMinor` 的**带符号**差额。
    ///
    /// 口径：`BalanceService` 对 `.adjustment` 执行 `balance += txn.amountMinor`，
    /// 所以 `delta = target - current`（正加负减），写库后 `current + delta == target`。
    /// - 当 `target == current`（差额为 0）时返回 nil（不写流水）。
    /// - 绝不取 `abs`；极端 `Int64` 边界相减溢出时使用 `saturatingSub` 保证非零且方向正确、不崩溃。
    static func calibrationAdjustmentMinor(targetSignedMinor: Int64, currentSignedMinor: Int64) -> Int64? {
        guard targetSignedMinor != currentSignedMinor else { return nil }
        if let exact = MoneyArithmetic.checkedSub(targetSignedMinor, currentSignedMinor), exact != 0 {
            return exact
        }
        return MoneyArithmetic.saturatingSub(targetSignedMinor, currentSignedMinor)
    }

    // MARK: - 记账草稿构造

    private static let incomeKeywords: [String] = [
        "工资", "奖金", "年终奖", "绩效", "收入", "到账", "进账", "报销到账", "报销打款",
        "收款", "分红", "利息", "收到", "赚了", "卖了", "外快", "兼职收入", "兼职", "压岁钱", "收红包", "报销"
    ]

    private static let refundKeywords: [String] = ["退款", "退回", "退货", "退货款"]

    private static let transferKeywords: [String] = ["转账", "转到", "转给", "汇款"]

    private struct KeywordRule {
        let target: String
        let keywords: [String]
    }

    // 分类名对齐 v14（交通出行/养车用车、话费/宽带网络、美妆护肤、家用电器；无报销/转账消费分类），纯字符串不依赖 SwiftData。
    private static let expenseKeywordRules: [KeywordRule] = [
        KeywordRule(target: "餐饮", keywords: [
            "午饭", "午餐", "晚饭", "晚餐", "早饭", "早餐", "夜宵", "宵夜", "外卖", "咖啡", "奶茶",
            "火锅", "烧烤", "麻辣烫", "拉面", "面馆", "煎饼", "包子", "快餐", "聚餐", "请客",
            "吃饭", "甜点", "蛋糕", "面包", "寿司", "烤肉", "星巴克", "瑞幸", "库迪", "麦当劳", "肯德基",
            "海底捞", "沙县", "蜜雪冰城", "喜茶", "霸王茶姬", "美团外卖", "饿了么", "买菜", "菜市场",
            "生鲜", "水果"
        ]),
        KeywordRule(target: "烟酒", keywords: ["香烟", "烟酒", "白酒", "啤酒", "红酒"]),
        KeywordRule(target: "日用", keywords: [
            "超市", "便利店", "盒马", "永辉", "沃尔玛", "山姆", "纸巾", "洗衣液", "洗发水", "牙膏", "日用品"
        ]),
        KeywordRule(target: "服饰鞋包", keywords: [
            "衣服", "服饰", "裤子", "鞋子", "买鞋", "运动鞋", "优衣库", "屈臣氏"
        ]),
        KeywordRule(target: "美妆护肤", keywords: [
            "美妆", "护肤", "化妆品", "口红", "面膜", "香水"
        ]),
        KeywordRule(target: "家用电器", keywords: [
            "家用电器", "家电", "冰箱", "空调", "洗衣机", "电视机", "热水器", "微波炉"
        ]),
        KeywordRule(target: "交通出行", keywords: [
            "交通", "打车", "滴滴", "出租车", "网约车", "地铁", "公交", "共享单车", "高铁", "火车", "动车", "巴士"
        ]),
        KeywordRule(target: "养车用车", keywords: [
            "加油", "油费", "中石化", "中石油", "停车", "停车费", "高速费", "过路费", "ETC", "etc",
            "洗车", "汽车保养", "保养", "爱车养车", "养车"
        ]),
        KeywordRule(target: "水费", keywords: ["水费", "自来水", "水业", "供水"]),
        KeywordRule(target: "电费", keywords: ["电费", "国家电网", "国网", "电网"]),
        KeywordRule(target: "燃气费", keywords: ["燃气费", "燃气", "天然气", "煤气"]),
        KeywordRule(target: "居住", keywords: [
            "房租", "租金", "物业费", "物业", "房东", "暖气", "取暖", "装修", "家具", "维修"
        ]),
        KeywordRule(target: "话费", keywords: [
            "话费", "手机费", "流量", "月租", "话费充值", "手机充值", "中国移动", "中国联通", "中国电信"
        ]),
        KeywordRule(target: "宽带网络", keywords: ["宽带", "光纤", "宽带安装", "宽带费"]),
        KeywordRule(target: "购物", keywords: ["淘宝", "天猫", "京东", "拼多多", "得物", "小红书", "抖音", "宜家"]),
        KeywordRule(target: "娱乐", keywords: ["电影", "电影票", "影院", "游戏", "KTV", "演出", "剧本杀", "演唱会", "网吧"]),
        KeywordRule(target: "运动", keywords: ["健身", "健身房", "游泳", "羽毛球", "篮球", "足球", "网球", "瑜伽", "跑步", "骑行"]),
        KeywordRule(target: "医疗", keywords: ["医院", "挂号", "药店", "买药", "体检", "看病", "牙科", "诊所", "疫苗"]),
        KeywordRule(target: "教育", keywords: ["学费", "培训", "课程", "网课", "买书", "图书", "教材", "考试费"]),
        KeywordRule(target: "人情往来", keywords: ["红包", "礼金", "份子钱", "份子", "礼物", "送礼"]),
        KeywordRule(target: "旅行", keywords: ["机票", "酒店", "民宿", "门票", "景区", "旅行", "旅游", "携程", "去哪儿", "12306"]),
        KeywordRule(target: "数码", keywords: ["手机", "电脑", "笔记本", "平板", "耳机", "相机", "键盘", "显示器", "充电器", "充电宝"]),
        KeywordRule(target: "宠物", keywords: ["猫粮", "狗粮", "宠物", "猫砂"]),
        KeywordRule(target: "母婴", keywords: ["奶粉", "尿布", "尿不湿", "婴儿", "童装"]),
        KeywordRule(target: "保险", keywords: ["保险", "保费", "车险", "意外险"]),
        KeywordRule(target: "金融", keywords: ["手续费", "年费", "罚息", "滞纳金"]),
        KeywordRule(target: "生活服务", keywords: ["理发", "洗头", "洗衣", "干洗", "快递", "顺丰", "家政", "保洁"]),
        KeywordRule(target: "软件订阅", keywords: ["会员", "订阅", "爱奇艺", "腾讯视频", "网易云音乐", "哔哩哔哩", "云服务"])
    ]

    private static let incomeKeywordRules: [KeywordRule] = [
        KeywordRule(target: "工资", keywords: ["工资", "发薪", "薪水"]),
        KeywordRule(target: "奖金", keywords: ["奖金", "年终奖", "绩效", "提成"]),
        KeywordRule(target: "兼职", keywords: ["兼职", "外快", "私活"]),
        KeywordRule(target: "投资收益", keywords: ["分红", "利息", "理财收益", "股息"]),
        KeywordRule(target: "退款", keywords: ["退款", "退回", "退货款"]),
        KeywordRule(target: "闲置收入", keywords: ["卖闲置", "闲鱼", "卖了"]),
        KeywordRule(target: "红包收入", keywords: ["收红包", "红包收入", "压岁钱"])
    ]

    /// v14 新分类名 ↔ 用户自建/旧版同义分类名等价组（命中内置 target 后优先返回候选池里的原字符串）。
    private static let categoryAliasGroups: [[String]] = [
        ["交通出行", "交通", "出行交通"],
        ["话费", "通讯"],
        ["宽带网络", "宽带", "通讯"],
        ["养车用车", "养车", "爱车养车"]
    ]

    /// 当等价组里也没有候选时，次级旧分类名兜底（如养车规则在只有旧「交通」分类的账本里落到「交通」）。
    private static let categorySecondaryAliases: [String: [String]] = [
        "养车用车": ["交通"],
        "话费": ["通讯"],
        "宽带网络": ["通讯"]
    ]

    private static let payeeAliases: [(keyword: String, name: String)] = [
        ("瑞幸咖啡", "瑞幸"), ("瑞幸", "瑞幸"), ("星巴克", "星巴克"), ("库迪", "库迪"),
        ("麦当劳", "麦当劳"), ("肯德基", "肯德基"), ("海底捞", "海底捞"), ("美团外卖", "美团"), ("美团", "美团"),
        ("饿了么", "饿了么"), ("滴滴出行", "滴滴"), ("滴滴", "滴滴"), ("京东", "京东"), ("淘宝", "淘宝"),
        ("拼多多", "拼多多"), ("山姆", "山姆"), ("盒马", "盒马"), ("优衣库", "优衣库"), ("携程", "携程"),
        ("顺丰", "顺丰"), ("中国移动", "中国移动"), ("中国联通", "中国联通"), ("中国电信", "中国电信")
    ].sorted { $0.keyword.count > $1.keyword.count }

    private static func makeLedgerItem(from utterance: String, context: LocalParseContext) -> LedgerItemDraft {
        var draft = LedgerItemDraft()

        // 方向判定
        if containsAny(utterance, refundKeywords) {
            draft.direction = .refund
        } else if containsAny(utterance, transferKeywords) {
            draft.direction = .transfer
        } else if containsAny(utterance, incomeKeywords) {
            draft.direction = .income
        } else {
            draft.direction = .expense
        }

        // 日期
        let dateInfo = extractDateHint(in: utterance, now: context.now, calendar: context.calendar)
        draft.dateHint = dateInfo.date
        draft.daysAgoHint = dateInfo.daysAgo

        // 账户提示 & 商家 & 备注
        draft.accountNameHint = resolveAccountNameHint(in: utterance, accountNames: context.accountNames)
        draft.payee = resolvePayee(in: utterance)
        draft.note = extractNote(in: utterance)

        // 特殊隔离保护：账户余额陈述不应硬当成消费/收入金额
        let hasBalanceCue = utterance.contains("余额") || utterance.contains("欠款")
        let hasExpenseAction = LedgerRegex.firstRange(#"花了|买了|消费|支付|付了|吃饭|午饭|晚饭|早饭|早餐|午餐|晚餐|打车|购物|还了|交了"#, in: utterance) != nil
        if utterance.contains("余额"), hasBalanceCue, !hasExpenseAction {
            draft.amountMinor = nil
            draft.categoryNameHint = nil
            draft.confidence = 0.2
            draft.warnings.append("这像是在说账户余额，不是一笔消费。")
            return draft
        }

        // 金额：优先改口结果；无改口时用 bestAmountMatch（支持 原价99优惠10实付89）
        let prefText = SpokenAmountParser.preferredAmountText(in: utterance)
        let preferredMinor = prefText.isEmpty ? nil : SpokenAmountParser.amountMinor(fromPhrase: prefText)
        let hasCorrectionMarker = LedgerRegex.firstRange(#"不对|改成|改为|不是|说错了|应该是"#, in: utterance) != nil

        if let minor = preferredMinor {
            draft.amountMinor = minor
            draft.confidence = hasCorrectionMarker ? 0.9 : 0.88
            if !hasCorrectionMarker {
                let distinctAmounts = Set(SpokenAmountParser.allAmounts(in: utterance).map(\.minor))
                if distinctAmounts.count > 1 {
                    draft.confidence = 0.7
                    draft.warnings.append("听到多个金额，已选 \(Money.format(minor))，请核对。")
                }
            }
        } else {
            draft.amountMinor = nil
            draft.confidence = 0.3
            draft.warnings.append("没听出金额，请补充。")
        }

        draft.categoryNameHint = resolveCategoryHint(
            text: utterance,
            direction: draft.direction,
            categoryNames: context.categoryNames
        )
        if draft.amountMinor == nil {
            draft.confidence = min(draft.confidence, 0.35)
        }
        return draft
    }

    private static func resolveCategoryHint(text: String, direction: LedgerDirection, categoryNames: [String]) -> String? {
        let target: String? = {
            switch direction {
            case .refund:
                if let hit = bestKeywordRule(in: text, rules: incomeKeywordRules) { return hit }
                return "退款"
            case .income:
                if let hit = bestKeywordRule(in: text, rules: incomeKeywordRules) { return hit }
                return bestKeywordRule(in: text, rules: expenseKeywordRules)
            case .transfer:
                return "转账"
            case .expense:
                return bestKeywordRule(in: text, rules: expenseKeywordRules)
            }
        }()

        if categoryNames.isEmpty {
            return direction == .transfer && target == "转账" ? "转账" : target
        }

        // 候选分类非空：优先精确匹配 target，其次名称包含匹配，再兜底直接包含候选名。
        if let target {
            if categoryNames.contains(target) { return target }
            let containing = categoryNames.filter { $0.contains(target) || target.contains($0) }
            if let best = containing.sorted(by: { $0.count < $1.count }).first {
                return best
            }
            // v14 目标名与候选池旧名/自建同义名字序不同（如「交通出行」vs「出行交通」）时按等价别名组匹配，返回候选原字符串
            for group in categoryAliasGroups where group.contains(target) {
                if let matched = categoryNames.first(where: { group.contains($0) }) {
                    return matched
                }
            }
            if let secondary = categorySecondaryAliases[target] {
                if let matched = categoryNames.first(where: { secondary.contains($0) }) {
                    return matched
                }
            }
        }
        let directHits = categoryNames.filter { !$0.isEmpty && text.contains($0) }
        return directHits.sorted(by: { $0.count > $1.count }).first
    }

    private static func bestKeywordRule(in text: String, rules: [KeywordRule]) -> String? {
        var best: (target: String, length: Int)? = nil
        for rule in rules {
            for keyword in rule.keywords where text.contains(keyword) {
                if best == nil || keyword.count > best!.length {
                    best = (rule.target, keyword.count)
                }
            }
        }
        return best?.target
    }

    private static func resolveAccountNameHint(in text: String, accountNames: [String]) -> String? {
        if !accountNames.isEmpty {
            let direct = accountNames.filter { !$0.isEmpty && text.contains($0) }
            if let best = direct.sorted(by: { $0.count > $1.count }).first {
                return best
            }
            if let tail = extractCardTail(in: text) {
                if let hit = accountNames.first(where: { $0.contains(tail) }) {
                    return hit
                }
            }
        }

        if let bank = findBank(in: text) {
            if !accountNames.isEmpty {
                let brand = brandShortName(for: bank.id)
                let bankMatches = accountNames.filter { name in
                    name.contains(bank.keyword)
                        || name.contains(bank.surfaceContainsKey)
                        || (brand != nil && name.contains(brand!))
                }
                if !bankMatches.isEmpty {
                    let wantsCredit = text.contains("信用卡")
                    let creditMatches = bankMatches.filter { $0.contains("信用") }
                    let debitMatches = bankMatches.filter { !$0.contains("信用") }
                    if wantsCredit, let hit = creditMatches.first { return hit }
                    if !wantsCredit, let hit = debitMatches.first { return hit }
                    return bankMatches.first
                }
            }
            return bank.keyword
        }
        if text.contains("现金") { return "现金" }
        return nil
    }

    private static func resolvePayee(in text: String) -> String? {
        for alias in payeeAliases where text.contains(alias.keyword) {
            return alias.name
        }
        if let m = firstRegexMatch(#"给\s*([\u4e00-\u9fa5]{2,3})\s*(?:转账|转|发红包|还)"#, in: text),
           let name = captureGroup(m, 1, in: text) {
            let blocked = ["手机", "话费", "房东"]
            if !blocked.contains(name) { return name }
        }
        return nil
    }

    private static func extractNote(in text: String) -> String? {
        for marker in ["备注:", "备注：", "备注是"] {
            if let r = text.range(of: marker) {
                let tail = String(text[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty { return String(tail.prefix(80)) }
            }
        }
        return nil
    }

    private static func extractDateHint(in text: String, now: Date, calendar: Calendar) -> (date: Date?, daysAgo: Int?) {
        let todayStart = calendar.startOfDay(for: now)

        func daysAgoValue(for date: Date) -> Int? {
            calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: todayStart).day
        }

        // 1) yyyy-MM-dd / yyyy/M/d / yyyy年M月d日
        if let m = firstRegexMatch(#"(\d{4})\s*[-/年]\s*(\d{1,2})\s*[-/月]\s*(\d{1,2})\s*[日号]?"#, in: text),
           let ys = captureGroup(m, 1, in: text), let y = Int(ys),
           let ms = captureGroup(m, 2, in: text), let mo = Int(ms),
           let ds = captureGroup(m, 3, in: text), let d = Int(ds),
           let date = makeValidDate(year: y, month: mo, day: d, calendar: calendar) {
            return (date, daysAgoValue(for: date))
        }

        // 2) M月d日 / M月d号（支持阿拉伯与中文数字）
        if let m = firstRegexMatch(#"([0-9零〇一二两三四五六七八九十]{1,3})\s*月\s*([0-9零〇一二两三四五六七八九十]{1,3})\s*[日号]"#, in: text),
           let ms = captureGroup(m, 1, in: text),
           let mo = flexibleInt(ms), (1...12).contains(mo),
           let ds = captureGroup(m, 2, in: text),
           let d = flexibleInt(ds), (1...31).contains(d) {
            let currentYear = calendar.component(.year, from: now)
            if var date = makeValidDate(year: currentYear, month: mo, day: d, calendar: calendar) {
                if date > now {
                    date = makeValidDate(year: currentYear - 1, month: mo, day: d, calendar: calendar) ?? date
                }
                return (date, daysAgoValue(for: date))
            }
        }

        // 3) 相对日
        let relatives: [(word: String, offset: Int)] = [
            ("大前天", -3), ("前天", -2), ("昨天", -1), ("昨日", -1), ("今天", 0), ("今日", 0)
        ]
        for item in relatives where text.contains(item.word) {
            if let date = calendar.date(byAdding: .day, value: item.offset, to: todayStart) {
                return (date, -item.offset)
            }
        }

        // 4) N 天前（阿拉伯或中文）
        if let m = firstRegexMatch(#"([0-9零〇一二两三四五六七八九十]{1,3})\s*天前"#, in: text),
           let ns = captureGroup(m, 1, in: text),
           let days = flexibleInt(ns), (1...3650).contains(days),
           let date = calendar.date(byAdding: .day, value: -days, to: todayStart) {
            return (date, days)
        }

        return (nil, nil)
    }

    private static func makeValidDate(year: Int, month: Int, day: Int, calendar: Calendar) -> Date? {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = calendar.date(from: comps) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == year, back.month == month, back.day == day else { return nil }
        return calendar.startOfDay(for: date)
    }

    // MARK: - 账户草稿抽取

    private struct BankHit {
        let keyword: String
        let id: String
        let brand: String?
        var surfaceContainsKey: String { keyword }
    }

    private static let bankAliasTable: [(keyword: String, id: String, brand: String?)] = [
        ("招商银行", "cmb", "招商"), ("招行", "cmb", "招商"),
        ("工商银行", "icbc", "工商"), ("工行", "icbc", "工商"),
        ("建设银行", "ccb", "建设"), ("建行", "ccb", "建设"),
        ("农业银行", "abc", "农业"), ("农行", "abc", "农业"),
        ("中国银行", "boc", "中行"), ("中行", "boc", "中行"),
        ("交通银行", "bocom", "交行"), ("交行", "bocom", "交行"),
        ("邮储银行", "psbc", "邮储"), ("邮储", "psbc", "邮储"),
        ("中信银行", "citic", "中信"), ("中信", "citic", "中信"),
        ("浦发银行", "spdb", "浦发"), ("浦发", "spdb", "浦发"),
        ("民生银行", "cmbc", "民生"), ("民生", "cmbc", "民生"),
        ("兴业银行", "cib", "兴业"), ("兴业", "cib", "兴业"),
        ("光大银行", "ceb", "光大"), ("光大", "ceb", "光大"),
        ("华夏银行", "hxb", "华夏"), ("广发银行", "cgb", "广发"), ("广发", "cgb", "广发"),
        ("平安银行", "pab", "平安"),
        ("上海银行", "bosh", "上海"), ("北京银行", "bob", "北京"),
        ("网商银行", "mybank", "网商"), ("网商", "mybank", "网商"),
        ("微众银行", "webank", "微众"), ("微众", "webank", "微众"),
        ("宁波银行", "nbcb", "宁波"),
        ("微信零钱", "wechat", nil), ("微信支付", "wechat", nil), ("微信", "wechat", nil),
        ("支付宝", "alipay", nil), ("零钱通", "lqt", nil), ("余额宝", "yeb", nil),
        ("花呗", "huabei", nil), ("借呗", "jiebei", nil),
        ("京东白条", "jdbt", nil), ("白条", "jdbt", nil),
        ("抖音月付", "douyin", nil), ("美团月付", "meituan", nil),
        ("云闪付", "unionpay", nil), ("数字人民币", "szrmb", nil), ("抖音钱包", "dywallet", nil),
        ("现金", "cash", nil)
    ].sorted { $0.keyword.count > $1.keyword.count }

    private static func findBank(in text: String) -> BankHit? {
        for entry in bankAliasTable where text.contains(entry.keyword) {
            return BankHit(keyword: entry.keyword, id: entry.id, brand: entry.brand)
        }
        return nil
    }

    private static func brandShortName(for bankId: String) -> String? {
        for entry in bankAliasTable where entry.id == bankId {
            if let b = entry.brand { return b }
        }
        switch bankId {
        case "wechat": return "微信"
        case "alipay": return "支付宝"
        case "mybank": return "网商"
        case "webank": return "微众"
        case "nbcb": return "宁波"
        default: return nil
        }
    }

    private static func extractCardTail(in text: String) -> String? {
        let patterns = [
            #"(?:尾号|后四位|末四位|卡尾)\s*:?\s*(\d{4})(?!\d)"#,
            #"(\d{4})\s*(?:尾号|卡尾)"#,
            #"\*{2,}\s*(\d{4})(?!\d)"#,
            // 裸 4 位卡尾：紧跟在银行/卡种词后（如「XX储蓄卡1234余额…」「XX储蓄0088余额…」），
            // 保留前导零字符串不转 Int；后邻不得是数字、小数点或逗号，绝不把余额金额或长卡号当尾号。
            #"(?:储蓄卡|借记卡|信用卡|贷记卡|储蓄|银行卡|卡|银行)\s*[（(]?\s*(\d{4})(?![\d.,年])"#
        ]
        for p in patterns {
            if let m = firstRegexMatch(p, in: text), let tail = captureGroup(m, 1, in: text) {
                return tail
            }
        }
        return nil
    }

    /// 提取每月还款日（1–31）：支持「1月8到期」「8号还款」「还款日 8」「还款日：25」；未提及返回 nil，绝不用账单日冒充。
    private static func extractDueDay(in text: String) -> Int? {
        let patterns = [
            #"(?:\d{1,2}\s*月\s*)?(\d{1,2})\s*(?:日|号)?\s*(?:到期|还款(?!日))"#,
            #"(?:最后还款日|还款日|到期日|到期)\s*[:：为是]?\s*(?:每月)?\s*(\d{1,2})(?:日|号)?(?!\d)"#
        ]
        for p in patterns {
            if let m = firstRegexMatch(p, in: text),
               let raw = captureGroup(m, 1, in: text),
               let day = Int(raw), (1...31).contains(day) {
                return day
            }
        }
        return nil
    }

    /// 提取每月账单日（1–31）：仅在明确提到「账单日/出账日」时返回，未提及为 nil（不瞎猜账单日避免错算逾期）。
    private static func extractBillDay(in text: String) -> Int? {
        let patterns = [
            #"(?:账单日|出账日)\s*[:：为是]?\s*(?:每月)?\s*(\d{1,2})(?:日|号)?(?!\d)"#,
            #"每月\s*(\d{1,2})\s*(?:日|号)?\s*出账"#,
            #"(?:账单日|出账日)\s*[:：为是]\s*(\d{1,2})(?!\d)"#
        ]
        for p in patterns {
            if let m = firstRegexMatch(p, in: text),
               let raw = captureGroup(m, 1, in: text),
               let day = Int(raw), (1...31).contains(day) {
                return day
            }
        }
        return nil
    }

    private static func inferAccountKind(text: String, bankId: String?) -> AccountKindHint {
        if text.contains("现金") { return .cash }
        if containsAny(text, ["花呗", "白条", "月付", "信用付", "借呗"]) { return .bnpl }
        if text.contains("信用卡") || text.contains("贷记卡") { return .credit }
        if containsAny(text, ["储蓄卡", "借记卡", "工资卡", "储蓄"]) { return .debit }
        if containsAny(text, ["余额宝", "零钱通", "零钱", "支付宝", "微信", "云闪付", "钱包", "数字人民币"])
            || (bankId != nil && ["alipay", "wechat", "lqt", "yeb", "unionpay", "szrmb"].contains(bankId!)) {
            return .ewallet
        }
        if containsAny(text, ["交通卡", "公交卡", "地铁卡", "饭卡", "储值卡", "购物卡"]) { return .prepaid }
        if let bid = bankId, bid != "cash" {
            let bankIds: Set<String> = [
                "cmb", "icbc", "ccb", "abc", "boc", "bocom", "psbc", "citic", "spdb",
                "cmbc", "cib", "ceb", "hxb", "cgb", "pab", "bosh", "bob",
                "mybank", "webank", "nbcb"
            ]
            if bankIds.contains(bid) {
                if containsAny(text, ["欠", "额度", "信用"]) { return .credit }
                return .debit
            }
        }
        if text.contains("额度") { return .credit }
        return .other
    }

    private static func buildSuggestedName(text: String, bankId: String?, kind: AccountKindHint) -> String {
        if kind == .cash { return "现金" }
        let platformNames: [String: String] = [
            "alipay": "支付宝", "wechat": "微信零钱", "yeb": "余额宝", "lqt": "零钱通",
            "huabei": "花呗", "jiebei": "借呗", "jdbt": "京东白条", "meituan": "美团月付",
            "douyin": "抖音月付", "unionpay": "云闪付", "szrmb": "数字人民币", "dywallet": "抖音钱包"
        ]
        if let bid = bankId, let name = platformNames[bid] {
            return name
        }
        if let bid = bankId, let brand = brandShortName(for: bid) {
            let suffix: String
            switch kind {
            case .debit: suffix = "储蓄卡"
            case .credit: suffix = "信用卡"
            case .bnpl: suffix = "信用付"
            default: suffix = "银行卡"
            }
            return brand + suffix
        }
        switch kind {
        case .cash: return "现金"
        case .bnpl: return text.contains("月付") ? "月付" : "信用付"
        case .ewallet: return "电子钱包"
        case .prepaid: return "储值卡"
        case .debit: return "储蓄卡"
        case .credit: return "信用卡"
        case .other: return "其他账户"
        }
    }

    private static func isAccountStatement(_ text: String) -> Bool {
        let bank = findBank(in: text)
        let anchor = bank != nil || containsAny(text, [
            "储蓄卡", "借记卡", "信用卡", "银行卡", "银行", "储蓄", "现金", "零钱", "钱包", "账户", "工资卡"
        ])
        let balanceSignal = containsAny(text, ["余额", "欠款", "欠了", "负债", "待还", "额度"])
        if !anchor && !balanceSignal { return false }
        if !anchor && balanceSignal && text.contains("期") && text.contains("账单") { return false }
        // 无账户锚点的纯消费句（如「午饭花了32块」）不进入建账/校准
        if !anchor {
            let pureExpense = LedgerRegex.firstRange(#"午饭|晚饭|早饭|早餐|午餐|晚餐|外卖|奶茶|咖啡|买菜|购物|消费了|花了\d+[元块]?"#, in: text) != nil
            if pureExpense { return false }
        }
        return true
    }

    /// 账户话术分句：含换行时以换行为硬边界逐行处理（一行可含逗号分隔的尾号/到期日/欠款描述），
    /// 绝不跨行把下一行账户的「欠款/余额」并回上一行；无换行时按单句走原有切分与续句合并。
    private static func accountUtterances(from text: String) -> [String] {
        if text.contains("\n") || text.contains("\r") {
            var out: [String] = []
            for rawLine in text.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { continue }
                out.append(contentsOf: mergeAccountContinuations(splitUtterances(line)))
            }
            return out
        }
        return mergeAccountContinuations(splitUtterances(text))
    }

    /// 合并续句片段：如「中行信用卡尾号0000额度五万，已用额度八千」切开后，
    /// 第二段「已用额度八千」没有独立银行/账户主体，应并回上一段一起识别。
    /// 同理「卡名尾号，X月X到期，欠款Y」里的「X月X到期」「欠款Y」都必须并回前面的卡，不能裂成独立「其他账户」。
    private static func mergeAccountContinuations(_ utterances: [String]) -> [String] {
        var merged: [String] = []
        for u in utterances {
            guard let prev = merged.last else {
                merged.append(u)
                continue
            }
            let trimmed = u.trimmingCharacters(in: .whitespaces)
            let curBank = findBank(in: u)
            let prefixHit = [
                "已用", "其中", "待还", "校准", "实际余额", "调成", "改为", "改成", "调整为",
                "还款日", "账单日", "到期", "欠款", "欠了", "尾号", "卡尾"
            ].contains(where: { trimmed.hasPrefix($0) })
            let dateDueHit = LedgerRegex.firstRange(#"^\d{1,2}\s*月\s*\d{1,2}\s*(?:日|号)?\s*(?:到期|还款)"#, in: trimmed) != nil
            let startsContinuation = prefixHit || dateDueHit
            let curIsStandaloneAccount = !startsContinuation && (
                (curBank != nil && curBank!.id != "cash") || containsAny(u, ["储蓄卡", "信用卡", "借记卡", "现金", "零钱通", "余额宝"])
            )
            let prevHasAccountAnchor = findBank(in: prev) != nil || containsAny(prev, ["卡", "现金", "钱包"])
            let balanceContinuation = prevHasAccountAnchor
                && curBank == nil
                && LedgerRegex.firstRange(#"^余额\s*(?:(?:为|是)\s*)?[:：]?\s*(?:\d|负|零|一|二|两|三|四|五|六|七|八|九|十)"#, in: trimmed) != nil
            let followsLimitContinuation = prev.contains("额度")
                && ["欠", "余额", "实际"].contains(where: { trimmed.hasPrefix($0) })
                && curBank == nil

            if (startsContinuation && !curIsStandaloneAccount) || balanceContinuation || followsLimitContinuation {
                merged[merged.count - 1] = prev + "，" + u
            } else {
                merged.append(u)
            }
        }
        return merged
    }

    private struct AmountInfo {
        var magnitudeMinor: Int64       // 非负幅值（分）
        var isDebt: Bool                // 负债/负余额语义
        var signedTargetMinor: Int64    // 内部带符号目标余额（分）
        var hasExplicitTarget: Bool     // 是否找到了真实余额/欠款金额
        var limitOnly: Bool             // 是否只听到了信用额度
    }

    private static func makeAccountSetup(from utterance: String) -> AccountSetupDraft {
        let bank = findBank(in: utterance)
        let kind = inferAccountKind(text: utterance, bankId: bank?.id)
        let name = buildSuggestedName(text: utterance, bankId: bank?.id, kind: kind)
        let tail = extractCardTail(in: utterance)
        let info = extractAmountInfo(in: utterance, excludingTail: tail)

        var warnings: [String] = []
        if info.limitOnly {
            warnings.append("信用额度不是余额或欠款，请补充实际余额或欠款金额。")
        } else if !info.hasExplicitTarget {
            warnings.append("没识别到余额，已按 0 预填，请核对。")
        }

        return AccountSetupDraft(
            suggestedName: name,
            bankKeyword: bank?.keyword,
            bankId: bank?.id,
            cardTail: tail,
            accountKindHint: kind,
            balanceMinor: info.magnitudeMinor,
            isDebtBalance: info.isDebt,
            warnings: warnings,
            dueDay: extractDueDay(in: utterance),
            billDay: extractBillDay(in: utterance),
            hasExplicitTarget: info.hasExplicitTarget
        )
    }

    private static func makeAccountCalibration(from utterance: String, context: LocalParseContext) -> AccountCalibrationDraft {
        let bank = findBank(in: utterance)
        let kind = inferAccountKind(text: utterance, bankId: bank?.id)
        let name = buildSuggestedName(text: utterance, bankId: bank?.id, kind: kind)
        let tail = extractCardTail(in: utterance)
        let info = extractAmountInfo(in: utterance, excludingTail: tail)

        var setupWarnings: [String] = []
        if info.limitOnly {
            setupWarnings.append("信用额度不是校准目标余额，请勿用额度校准。")
        }
        let setup = AccountSetupDraft(
            suggestedName: name,
            bankKeyword: bank?.keyword,
            bankId: bank?.id,
            cardTail: tail,
            accountKindHint: kind,
            balanceMinor: info.magnitudeMinor,
            isDebtBalance: info.isDebt,
            warnings: setupWarnings,
            dueDay: extractDueDay(in: utterance),
            billDay: extractBillDay(in: utterance),
            hasExplicitTarget: info.hasExplicitTarget
        )

        // 当前带符号余额优先级：句中明确「当前余额/原余额/账面余额」> context.currentSignedBalanceMinor > context.currentBalancesMinor 映射
        var current: Int64? = nil
        for kw in ["当前余额", "现在余额", "原余额", "账面余额"] {
            if let hit = amountAfterKeyword(in: utterance, keyword: kw) {
                current = hit.negative ? -hit.minor : hit.minor
                break
            }
        }
        if current == nil { current = context.currentSignedBalanceMinor }
        if current == nil {
            var lookupKeys: [String] = []
            if let tail { lookupKeys.append(tail) }
            lookupKeys.append(name)
            if let bk = bank?.keyword { lookupKeys.append(bk) }
            if let bid = bank?.id { lookupKeys.append(bid) }
            for key in lookupKeys {
                if let value = context.currentBalancesMinor[key] {
                    current = value
                    break
                }
            }
        }

        var warnings = setupWarnings
        if !info.hasExplicitTarget {
            warnings.append("未识别到明确的目标余额，已跳过生成调整流水。")
        } else if current == nil {
            warnings.append("未提供当前余额，暂不能计算调整差额。")
        }

        let targetSigned = info.hasExplicitTarget ? info.signedTargetMinor : 0
        return AccountCalibrationDraft(
            setup: setup,
            targetSignedBalanceMinor: targetSigned,
            currentSignedBalanceMinor: current,
            hasExplicitTargetBalance: info.hasExplicitTarget,
            warnings: warnings
        )
    }

    /// 按关键词优先级提取账户余额/欠款数值。
    private static func extractAmountInfo(in text: String, excludingTail cardTail: String? = nil) -> AmountInfo {
        // 1) 已用额度 → 欠款（负债）
        if let hit = firstHit(in: text, keywords: ["已用额度", "已用"]) {
            return AmountInfo(magnitudeMinor: hit.minor, isDebt: true, signedTargetMinor: -hit.minor, hasExplicitTarget: true, limitOnly: false)
        }
        // 2) 溢缴 → 资产（正数）
        if let hit = firstHit(in: text, keywords: ["溢缴"]) {
            return AmountInfo(magnitudeMinor: hit.minor, isDebt: false, signedTargetMinor: hit.minor, hasExplicitTarget: true, limitOnly: false)
        }
        // 3) 欠款 / 待还 / 负债 / 应还 → 负债（负数）
        if let hit = firstHit(in: text, keywords: ["欠款", "欠了", "欠", "待还", "负债", "应还"]) {
            return AmountInfo(magnitudeMinor: hit.minor, isDebt: true, signedTargetMinor: -hit.minor, hasExplicitTarget: true, limitOnly: false)
        }
        // 4) 透支 → 负余额
        if let hit = firstHit(in: text, keywords: ["透支"]) {
            return AmountInfo(magnitudeMinor: hit.minor, isDebt: true, signedTargetMinor: -hit.minor, hasExplicitTarget: true, limitOnly: false)
        }
        // 5) 校准目标词（实际余额/应为/校准到等）
        if let hit = firstHit(in: text, keywords: ["实际余额", "正确余额", "校准到", "校准为", "调成", "改为", "改成", "调整为"]) {
            return AmountInfo(magnitudeMinor: hit.minor, isDebt: hit.negative, signedTargetMinor: hit.negative ? -hit.minor : hit.minor, hasExplicitTarget: true, limitOnly: false)
        }
        // 6) 余额
        if let hit = firstHit(in: text, keywords: ["余额"]) {
            return AmountInfo(magnitudeMinor: hit.minor, isDebt: hit.negative, signedTargetMinor: hit.negative ? -hit.minor : hit.minor, hasExplicitTarget: true, limitOnly: false)
        }
        // 7) 还有 / 剩余 / 剩
        if let hit = firstHit(in: text, keywords: ["还有", "剩余", "剩"]) {
            return AmountInfo(magnitudeMinor: hit.minor, isDebt: hit.negative, signedTargetMinor: hit.negative ? -hit.minor : hit.minor, hasExplicitTarget: true, limitOnly: false)
        }
        // 8) 兜底候选：剔除前面紧邻「额度」的金额（信用额度绝不当作余额/资产！）
        let norm = SpokenAmountParser.normalize(text)
        let candidates = SpokenAmountParser.allAmounts(in: norm)
        for candidate in candidates {
            let before = contextBefore(range: candidate.range, in: norm, length: 10)
            if LedgerRegex.firstRange(#"额度\s*$"#, in: before) != nil { continue }
            // 绝不把卡尾数字或紧邻「月/日/年/号」的日期数字当成余额
            if let sr = Range(candidate.range, in: norm) {
                let token = String(norm[sr])
                let after = String(norm[sr.upperBound...].prefix(2))
                if let tail = cardTail, !tail.isEmpty, token == tail { continue }
                if after.range(of: #"^(?:年|月|日|号)"#, options: .regularExpression) != nil { continue }
            }
            let near = contextBefore(range: candidate.range, in: norm, length: 3)
            let neg = near.hasSuffix("负")
            return AmountInfo(
                magnitudeMinor: candidate.minor,
                isDebt: neg,
                signedTargetMinor: neg ? -candidate.minor : candidate.minor,
                hasExplicitTarget: true,
                limitOnly: false
            )
        }

        return AmountInfo(
            magnitudeMinor: 0,
            isDebt: false,
            signedTargetMinor: 0,
            hasExplicitTarget: false,
            limitOnly: text.contains("额度")
        )
    }

    private static func firstHit(in text: String, keywords: [String]) -> (minor: Int64, negative: Bool)? {
        for kw in keywords {
            if let hit = amountAfterKeyword(in: text, keyword: kw) {
                return hit
            }
        }
        return nil
    }

    private static func amountAfterKeyword(in text: String, keyword: String) -> (minor: Int64, negative: Bool)? {
        guard let r = text.range(of: keyword) else { return nil }
        let sub = String(text[r.upperBound...])
        let trimmed = SpokenAmountParser.normalize(sub)
        let negative = LedgerRegex.firstRange(#"^(?:(?:为|是)\s*)?[:：]?\s*(?:负|-)"#, in: trimmed) != nil || trimmed.hasPrefix("透支")
        guard let match = SpokenAmountParser.allAmounts(in: sub).first else {
            // 「余额0 / 余额为0 / 余额0.00」：0 会被通用金额抽取的 minor > 0 过滤，这里对明确余额词后的 0 单独放行
            if LedgerRegex.firstRange(#"^(?:(?:为|是)\s*)?[:：]?\s*(?:负|-)?0(?:\.0+)?(?![\d.])"#, in: trimmed) != nil {
                return (0, negative)
            }
            return nil
        }
        return (match.minor, negative)
    }

    // MARK: - 基础工具

    private static func isASCIIDigit(_ ch: Character) -> Bool {
        ch >= "0" && ch <= "9"
    }

    private static func flexibleInt(_ token: String) -> Int? {
        let t = token.trimmingCharacters(in: .whitespaces)
        if LedgerRegex.firstRange(#"^\d+$"#, in: t) != nil {
            return Int(t)
        }
        guard let value = SpokenAmountParser.parseChineseInteger(t), value >= 0, value <= Int64(Int.max) else { return nil }
        return Int(value)
    }

    private static func secondarySplitIfNeeded(_ segment: String) -> [String] {
        let pattern = #"(?:\d{1,3}(?:,\d{3})+|\d+|[零〇一二两三四五六七八九十百千万亿]+)(?:块钱|块|元|圆)(?:[0-9零〇一二两三四五六七八九]{0,2})(?:[毛角分])?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [segment] }
        let full = NSRange(segment.startIndex..<segment.endIndex, in: segment)
        let matches = regex.matches(in: segment, options: [], range: full)
        guard matches.count >= 2 else { return [segment] }

        var pieces: [String] = []
        var currentStartIndex = segment.startIndex
        for idx in 1..<matches.count {
            guard let prevRange = Range(matches[idx - 1].range, in: segment),
                  let curRange = Range(matches[idx].range, in: segment),
                  prevRange.upperBound <= curRange.lowerBound else { continue }
            let gap = String(segment[prevRange.upperBound..<curRange.lowerBound])
            let gapHasChinese = gap.contains { $0 >= "\u{4e00}" && $0 <= "\u{9fff}" }
            let gapHasBlocker = LedgerRegex.firstRange(#"不对|不是|改|说错|优惠|原价|立减|满减"#, in: gap) != nil
            guard !gap.isEmpty, gap.count <= 12, gapHasChinese, !gapHasBlocker else { continue }

            let piece = SpokenAmountParser.normalize(String(segment[currentStartIndex..<prevRange.upperBound]))
            if !piece.isEmpty { pieces.append(piece) }
            currentStartIndex = prevRange.upperBound
        }
        let tailPiece = SpokenAmountParser.normalize(String(segment[currentStartIndex...]))
        if !tailPiece.isEmpty { pieces.append(tailPiece) }
        return pieces.isEmpty ? [segment] : pieces
    }

    private static func containsAny(_ text: String, _ keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }

    private static func firstRegexMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text))
    }

    private static func captureGroup(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let r = match.range(at: index)
        guard r.location != NSNotFound, let sr = Range(r, in: text) else { return nil }
        return String(text[sr])
    }

    private static func contextBefore(range: NSRange, in text: String, length: Int) -> String {
        guard let r = Range(range, in: text) else { return "" }
        let start = text.index(r.lowerBound, offsetBy: -length, limitedBy: text.startIndex) ?? text.startIndex
        return String(text[start..<r.lowerBound])
    }
}
