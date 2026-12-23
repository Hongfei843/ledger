import Foundation
import SwiftData

/// 首次启动与升级时的内置数据。
/// 分类刻意保持「宽口径」——覆盖要全，但一屏能扫完，避免记账时选择困难。
enum SeedData {
    struct CategorySeed {
        let name: String
        let emoji: String
        /// 分类主题色：同时用于分类图标底衬、环形图、排行条、月报分类色。
        /// 必须是「能互相区分」的中低饱和度色，否则环形图会看成一片。
        let colorHex: String
    }

    private static let versionKey = "seed.categories.version"
    /// 12：分类体系 v12（2026-12-23 按真实流水二次校准）——「覆盖全，但不过分细」。
    /// 在 v11（25 支出）基础上：
    /// - 合并：水电燃气 / 装修家居 / 运动健身 → 并入 居住 / 休闲娱乐；
    /// - 独立：日用里把衣服美妆拆成「服饰美容」（真实账单里服饰类消费不少，混在日用品里看不出）；
    /// - 改名：日用 → 日用买菜、娱乐 → 休闲娱乐、订阅 → 软件订阅；
    /// - 保留 宠物 / 母婴 / 旅行 / 教育 / 保险 等低频但真实的场景，不为了少几格砍掉覆盖面。
    /// 现为 23 支出 + 11 收入。
    static let currentVersion = 12

    /// 已经写进 UserDefaults 的种子版本（升级自检用）。
    static var storedVersion: Int { UserDefaults.standard.integer(forKey: versionKey) }

    /// 支出分类：23 个一级（v12）。原则：覆盖全、不过分细、按真实频率与金额。
    /// 一级是统计与环形图的粒度；二级（早餐/外卖/养车/水费…）只作为记账时的提示，不单独建分类。
    /// 顺序 = 都没用过时的默认顺序：先把每天都可能用到的排前面，低频场景靠后；
    /// 记账页会再按实际使用频次动态排序（越常用越靠前）。
    static let expenseCategories: [CategorySeed] = [
        CategorySeed(name: "餐饮", emoji: "🍜", colorHex: "B4644A"),
        CategorySeed(name: "日用买菜", emoji: "🧻", colorHex: "7E8B54"),
        CategorySeed(name: "服饰美容", emoji: "👕", colorHex: "A8768C"),
        CategorySeed(name: "数码", emoji: "💻", colorHex: "6E7FA8"),
        CategorySeed(name: "交通", emoji: "🚇", colorHex: "5B7C99"),
        CategorySeed(name: "居住", emoji: "🏠", colorHex: "9C8467"),
        CategorySeed(name: "通讯", emoji: "📱", colorHex: "5E8A82"),
        CategorySeed(name: "软件订阅", emoji: "🔔", colorHex: "7B6E8A"),
        CategorySeed(name: "购物", emoji: "🛍️", colorHex: "B9855E"),
        CategorySeed(name: "医疗", emoji: "💊", colorHex: "B07C7C"),
        CategorySeed(name: "休闲娱乐", emoji: "🎮", colorHex: "8A6FA8"),
        CategorySeed(name: "旅行", emoji: "✈️", colorHex: "4E8FA8"),
        CategorySeed(name: "教育", emoji: "📚", colorHex: "4F7C8B"),
        CategorySeed(name: "人情往来", emoji: "🎁", colorHex: "B57491"),
        CategorySeed(name: "生活服务", emoji: "✂️", colorHex: "8E6F8F"),
        CategorySeed(name: "保险", emoji: "🛡️", colorHex: "5A8A78"),
        CategorySeed(name: "金融", emoji: "💳", colorHex: "6F757F"),
        CategorySeed(name: "闲置", emoji: "♻️", colorHex: "6F8B7A"),
        CategorySeed(name: "宠物", emoji: "🐱", colorHex: "8C7B45"),
        CategorySeed(name: "母婴", emoji: "🍼", colorHex: "C08A96"),
        CategorySeed(name: "报销", emoji: "📎", colorHex: "9AA39E"),
        CategorySeed(name: "转账", emoji: "🔄", colorHex: "78909C"),
        CategorySeed(name: "其他", emoji: "📦", colorHex: "8E8E93")
    ]

    /// 旧分类名 → 新分类名（v12 合并表，含 v10/v11 的历史旧名）。名字是唯一可靠的识别键：
    /// 旧类被软删，历史流水改挂到新类，统计口径与环形图颜色都不跳。
    /// 约束：旧名不能再出现在 seed 里；目标必须是 seed 里的支出分类；不允许链式合并（A→B、B→C）。
    static let categoryMerges: [String: String] = [
        // v12：合并 / 改名
        "日用": "日用买菜",
        "娱乐": "休闲娱乐",
        "运动健身": "休闲娱乐",
        "订阅": "软件订阅",
        "订阅服务": "软件订阅",
        "水电燃气": "居住",
        "水电": "居住",
        "水费": "居住",
        "电费": "居住",
        "燃气费": "居住",
        "装修家居": "居住",
        "居家维修": "居住",
        "维修": "居住",
        "装修": "居住",
        "家居": "居住",
        "家电": "居住",
        // v12：服饰美妆从日用拆回独立一级
        "买菜": "日用买菜",
        "服饰": "服饰美容",
        "美妆": "服饰美容",
        // 更早版本的历史旧名
        "加油": "交通",
        "加油充电": "交通",
        "打车": "交通",
        "房租": "居住",
        "物业费": "居住",
        "宽带": "通讯",
        "读书": "教育",
        "文具": "教育",
        "学习": "教育",
        "书籍": "教育",
        "人情": "人情往来",
        "住宿": "旅行",
        "家政": "生活服务",
        "金融费用": "金融",
        "报销差额": "报销"
    ]

    /// 旧收入分类 → 新收入分类（v10）。收入侧同样要合并，否则升级后会多出「分红」「卖闲置」等孤儿分类。
    static let incomeMerges: [String: String] = [
        "分红": "投资收益",
        "利息收入": "投资收益",
        "卖闲置": "闲置收入",
        "闲置": "闲置收入",
        "红包": "红包收入",
        "其他": "其他收入"
    ]

    static let incomeCategories: [CategorySeed] = [
        CategorySeed(name: "工资", emoji: "💰", colorHex: "4F7C6B"),
        CategorySeed(name: "奖金", emoji: "🏆", colorHex: "B08A3E"),
        CategorySeed(name: "兼职", emoji: "💼", colorHex: "6389A6"),
        CategorySeed(name: "投资收益", emoji: "📈", colorHex: "4E6D63"),
        CategorySeed(name: "报销收入", emoji: "🧾", colorHex: "6E8A9B"),
        CategorySeed(name: "退款", emoji: "↩️", colorHex: "6E7A85"),
        CategorySeed(name: "租金收入", emoji: "🏠", colorHex: "8A7A5C"),
        CategorySeed(name: "红包收入", emoji: "🧧", colorHex: "C0605A"),
        CategorySeed(name: "转账收入", emoji: "💸", colorHex: "7A8B6A"),
        CategorySeed(name: "闲置收入", emoji: "♻️", colorHex: "7F9A86"),
        CategorySeed(name: "其他收入", emoji: "📦", colorHex: "7D8189")
    ]

    /// 一级分类 → 二级提示（v10）。二级**不是**数据库里的父子分类，只用于：
    /// 1) 导入账单时给「待确认」的流水一个更贴近的名字；
    /// 2) 记一笔时按商户名给快捷标签；
    /// 3) 详情页显示「餐饮 · 外卖」这种细读。
    /// 这样既有一眼看懂的层次，又不用为二级分类改迁移、筛选和统计。
    static let subcategoryHints: [String: [(keywords: [String], name: String)]] = [
        "餐饮": [
            (["早餐", "包子", "豆浆", "油条"], "早餐"),
            (["午餐", "午饭", "快餐", "盒饭"], "午餐"),
            (["晚餐", "晚饭"], "晚餐"),
            (["夜宵", "烧烤", "小龙虾"], "夜宵"),
            (["咖啡", "奶茶", "星巴克", "瑞幸", "喜茶", "蜜雪"], "咖啡奶茶"),
            (["外卖", "美团", "饿了么"], "外卖")
        ],
        "日用买菜": [
            (["超市", "盒马", "永辉", "沃尔玛", "便利店", "购物广场"], "超市"),
            (["水果", "生鲜", "菜市场", "农贸", "买菜", "鲜生"], "买菜生鲜"),
            (["纸巾", "洗衣液", "洗护", "清洁", "日用品"], "日用消耗")
        ],
        "服饰美容": [
            (["衣服", "服饰", "上衣", "T恤", "裤", "鞋", "帽", "裙", "箱包"], "服饰"),
            (["化妆品", "美妆", "护肤", "面膜", "香水", "口红"], "美妆护肤")
        ],
        "交通": [
            (["地铁", "公交", "公交卡"], "公共交通"),
            (["滴滴", "打车", "出租", "网约车"], "打车"),
            (["加油", "中石化", "中石油", "充电桩"], "加油充电"),
            (["停车", "高速", "ETC", "过路", "速通"], "停车过路"),
            (["共享单车", "哈啰", "青桔"], "共享单车"),
            (["保养", "维修", "洗车", "玻璃水", "汽车", "养车"], "养车用车")
        ],
        "居住": [
            (["房租", "租金", "房东"], "房租"),
            (["物业", "物业费"], "物业"),
            (["水费", "自来水", "水业"], "水费"),
            (["电费", "国网", "电网", "网上国网"], "电费"),
            (["燃气", "天然气"], "燃气费"),
            (["取暖", "暖气"], "取暖"),
            (["装修", "建材", "家具", "家电", "窗帘", "维修", "换锁"], "家居维修")
        ],
        "通讯": [
            (["话费", "中国移动", "中国联通", "中国电信"], "话费"),
            (["宽带", "流量", "物联", "流量卡"], "宽带流量")
        ],
        "购物": [
            (["淘宝", "天猫", "京东", "拼多多", "抖音"], "网购"),
            (["百货", "商城", "闪购"], "杂项")
        ],
        "软件订阅": [
            (["会员", "订阅", "视频", "音乐", "云服务", "iCloud", "App Store"], "会员订阅"),
            (["API", "api", "DeepSeek", "deepseek", "豆包", "服务器", "域名", "证书", "自签", "VPS"], "软件服务")
        ],
        "休闲娱乐": [
            (["电影", "影院", "演出", "话剧"], "影音演出"),
            (["游戏", "Steam", "充值"], "游戏"),
            (["KTV", "酒吧", "桌游", "剧本杀"], "聚会"),
            (["健身", "私教", "健身房", "羽毛球", "篮球", "游泳", "球场", "瑜伽"], "运动健身")
        ],
        "医疗": [
            (["医院", "挂号", "门诊"], "门诊"),
            (["药", "药房", "药店"], "买药"),
            (["体检", "洗牙", "牙科"], "体检齿科")
        ],
        "教育": [
            (["学费", "培训", "课程", "网课"], "课程"),
            (["书", "图书", "当当"], "书籍")
        ],
        "人情往来": [
            (["红包", "礼金", "份子"], "红包礼金"),
            (["礼物", "送礼"], "送礼")
        ],
        "旅行": [
            (["机票", "航班"], "机票"),
            (["酒店", "民宿", "住宿"], "住宿"),
            (["门票", "景区", "景点"], "门票")
        ],
        "数码": [
            (["手机", "电脑", "笔记本", "平板"], "硬件"),
            (["耳机", "相机", "键盘", "显示器"], "配件")
        ],
        "宠物": [
            (["猫粮", "狗粮", "宠物医院", "驱虫"], "口粮医疗")
        ],
        "母婴": [
            (["奶粉", "尿不湿", "尿布", "婴儿"], "奶粉尿布")
        ],
        "保险": [
            (["保费", "重疾", "医疗险", "车险"], "保费")
        ],
        "金融": [
            (["手续费", "利息", "年费", "税费", "服务费"], "手续费利息"),
            (["罚息", "滞纳金", "罚款"], "罚息")
        ],
        "生活服务": [
            (["理发", "美发", "剪发"], "理发"),
            (["洗衣", "洗鞋", "干洗"], "洗衣"),
            (["家政", "保洁", "钟点工"], "家政"),
            (["快递", "顺丰", "菜鸟", "寄件"], "快递")
        ],
        "闲置": [
            (["闲鱼", "二手", "转转"], "二手交易"),
            (["分账", "验机"], "平台服务")
        ],
        "报销": [
            (["报销差额", "差额"], "差额")
        ],
        "转账": [
            (["还款", "信用卡还款", "花呗"], "还款"),
            (["提现", "转账", "转出"], "转账"),
            (["投资", "理财", "余额宝", "基金"], "投资理财")
        ]
    ]

    /// 按一级分类 + 文本给出二级提示；匹配不上返回 nil（UI 直接不显示）。
    /// 全部分类的二级标签名（跨一级去重），用于从备注里识别「二级 · 备注」这种写法。
    static var allSubcategoryNames: Set<String> {
        Set(subcategoryHints.values.flatMap { hints in hints.map(\.name) })
    }

    /// 从备注里取出开头的二级标签（「咖啡奶茶 · 拿铁」→「咖啡奶茶」）。
    static func subcategoryTag(in note: String?) -> String? {
        guard let note, !note.isEmpty else { return nil }
        for name in allSubcategoryNames.sorted(by: { $0.count > $1.count }) {
            if note == name { return name }
            if note.hasPrefix(name + " · ") { return name }
        }
        return nil
    }

    /// 去掉备注开头的二级标签（「咖啡奶茶 · 拿铁」→「拿铁」），给列表行单独渲染标签用。
    static func strippingSubcategoryTag(_ note: String?) -> String? {
        guard let note, !note.isEmpty else { return nil }
        guard let tag = subcategoryTag(in: note) else { return note }
        let rest = note.dropFirst(tag.count).trimmingCharacters(in: .whitespaces)
        let cleaned = rest.hasPrefix("·") ? rest.dropFirst().trimmingCharacters(in: .whitespaces) : rest
        return cleaned.isEmpty ? nil : cleaned
    }

    static func subcategory(of primary: String, text: String) -> String? {
        guard let hints = subcategoryHints[primary] else { return nil }
        var best: (name: String, length: Int)?
        for hint in hints {
            for keyword in hint.keywords where text.contains(keyword) {
                if best == nil || keyword.count > best!.length {
                    best = (hint.name, keyword.count)
                }
            }
        }
        return best?.name
    }

    /// 幂等：首次建库，或按版本号补齐分类。
    /// 开发期不保留历史数据迁移逻辑，避免包袱；正式使用前会清库重来。
    static func bootstrapIfNeeded(context: ModelContext) {
        let books = (try? context.fetch(FetchDescriptor<Book>())) ?? []

        if books.isEmpty {
            createDefaultData(context: context)
            UserDefaults.standard.set(currentVersion, forKey: versionKey)
            return
        }

        let storedVersion = UserDefaults.standard.integer(forKey: versionKey)
        let needsGlobalUpgrade = storedVersion < currentVersion

        // 版本号是全局的，但「这个账本一条分类都没有」说明它还没初始化
        // （旧数据直接覆盖安装、或从备份恢复时漏了分类）。这种情况不能靠
        // 版本号挡掉，否则账本会一直停在「没有分类」的状态。
        let existing = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let booksWithCategories = Set(existing.map(\.bookId))

        var didChange = false
        for book in books where book.deletedAt == nil {
            if needsGlobalUpgrade || !booksWithCategories.contains(book.id) {
                topUpCategories(context: context, bookId: book.id)
                didChange = true
            }
        }
        if needsGlobalUpgrade || didChange {
            UserDefaults.standard.set(currentVersion, forKey: versionKey)
        }
    }

    private static func createDefaultData(context: ModelContext) {
        let book = Book()
        context.insert(book)

        insertCategories(expenseCategories, kind: .expense, bookId: book.id, startOrder: 0, context: context)
        insertCategories(incomeCategories, kind: .income, bookId: book.id, startOrder: 0, context: context)

        let cash = Account(bookId: book.id, name: "现金", type: .cash, iconEmoji: "💵", sortOrder: 0)
        let debit = Account(bookId: book.id, name: "储蓄卡", type: .debit, iconEmoji: "🏦", sortOrder: 1)
        let credit = Account(bookId: book.id, name: "信用卡", type: .credit, iconEmoji: "💳", colorHex: "C98A9B", sortOrder: 2)
        cash.bankId = "cash"
        debit.bankId = "other"
        credit.bankId = "other"
        context.insert(cash)
        context.insert(debit)
        context.insert(credit)

        PersistenceGuard.save(context, "写入默认数据")
        ensureCurrentBook(context: context)
    }

    /// 保证「当前账本」一定有值：没有就取第一个未删除的账本。
    /// BookScope.matches 现在遇到无当前账本时返回 false（宁可空白也不混账本），
    /// 所以这一步是启动期的兜底，缺了它老用户升级后会看到空列表。
    static func ensureCurrentBook(context: ModelContext) {
        guard BookScope.currentId == nil else { return }
        var descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.deletedAt == nil })
        descriptor.fetchLimit = 1
        guard let book = try? context.fetch(descriptor).first else { return }
        BookScope.setCurrent(book.id)
    }

    private static func insertCategories(
        _ seeds: [CategorySeed],
        kind: CategoryKind,
        bookId: UUID,
        startOrder: Int,
        context: ModelContext
    ) {
        for (offset, seed) in seeds.enumerated() {
            let category = Category(
                bookId: bookId,
                name: seed.name,
                kind: kind,
                iconEmoji: seed.emoji,
                colorHex: seed.colorHex,
                sortOrder: startOrder + offset,
                defaultReimbursable: seed.name == "交通" || seed.name == "旅行"
            )
            context.insert(category)
        }
    }

    /// 新建账本后立即补齐默认分类，不让用户面对无法分类的空白记账页。
    static func seedCategoriesIfNeeded(context: ModelContext, bookId: UUID) {
        topUpCategories(context: context, bookId: bookId)
    }

    /// 老用户升级：只补缺失的分类，不覆盖已有名称与排序偏好；
    /// 同时把「还没有主题色」（默认灰蓝或空）的分类补上 seed 色，
    /// 否则统计环形图会全部同色（batch 57 修复的正是这个回退）。
    private static func topUpCategories(context: ModelContext, bookId: UUID) {
        // 0) v9 合并必须先做：历史流水改挂到新分类、旧分类软删。
        //    先合并再补缺失，否则下面按 seed 名单补类时会把刚合并掉的旧名字又建一遍。
        mergeLegacyCategories(context: context, bookId: bookId)
        let existing = ((try? context.fetch(FetchDescriptor<Category>())) ?? []).filter { $0.bookId == bookId }
        // 归档分类也算「已存在」：否则 seed 升级或新建账本时会把归档项复活成同名重复分类。
        let existingExpense = Set(existing.filter { $0.kind == .expense && $0.deletedAt == nil }.map { $0.name })
        let existingIncome = Set(existing.filter { $0.kind == .income && $0.deletedAt == nil }.map { $0.name })

        // 1) 先补颜色（不新增行，只回填）
        let colorByName = Dictionary(
            (expenseCategories + incomeCategories).map { ($0.name, $0.colorHex) },
            uniquingKeysWith: { first, _ in first }
        )
        for category in existing
        where category.colorHex.isEmpty || category.colorHex == "5B7C99" || category.colorHex == "8E8E93" {
            if let hex = colorByName[category.name] {
                category.colorHex = hex
                category.updatedAt = Date()
            }
        }
        // 1b) 再补图标：老数据里 iconEmoji 为空的分类（真机上「家政没图标」就是这个）
        let emojiByName = Dictionary(
            (expenseCategories + incomeCategories).map { ($0.name, $0.emoji) },
            uniquingKeysWith: { first, _ in first }
        )
        for category in existing where category.iconEmoji.isEmpty {
            if let emoji = emojiByName[category.name] {
                category.iconEmoji = emoji
                category.updatedAt = Date()
            }
        }

        // 2) 再补缺失分类
        var order = (existing.filter { $0.kind == .expense }.map { $0.sortOrder }.max() ?? 0) + 1
        for seed in expenseCategories where !existingExpense.contains(seed.name) {
            let category = Category(
                bookId: bookId,
                name: seed.name,
                kind: .expense,
                iconEmoji: seed.emoji,
                colorHex: seed.colorHex,
                sortOrder: order,
                defaultReimbursable: seed.name == "交通" || seed.name == "旅行"
            )
            context.insert(category)
            order += 1
        }

        order = (existing.filter { $0.kind == .income }.map { $0.sortOrder }.max() ?? 0) + 1
        for seed in incomeCategories where !existingIncome.contains(seed.name) {
            let category = Category(
                bookId: bookId,
                name: seed.name,
                kind: .income,
                iconEmoji: seed.emoji,
                colorHex: seed.colorHex,
                sortOrder: order
            )
            context.insert(category)
            order += 1
        }

        PersistenceGuard.save(context, "写入默认数据")
    }

    /// v9 分类合并：按 `categoryMerges` 把旧分类并到新分类。
    /// 只认表里写死的旧 seed 名，且只处理「支出 + 未软删」，自建分类不会被误并；
    /// 流水改挂用 id 比较（不查名字），历史条目一条不丢。
    private static func mergeLegacyCategories(context: ModelContext, bookId: UUID) {
        mergeCategories(context: context, bookId: bookId, kind: .expense, merges: categoryMerges, seeds: expenseCategories)

        mergeCategories(context: context, bookId: bookId, kind: .income, merges: incomeMerges, seeds: incomeCategories)
    }

    /// 按 kind 合并旧分类：只认表里写死的旧 seed 名，自建分类不会被误并；
    /// 流水改挂用 id 比较（不查名字），历史条目一条不丢。
    private static func mergeCategories(
        context: ModelContext,
        bookId: UUID,
        kind: CategoryKind,
        merges: [String: String],
        seeds: [CategorySeed]
    ) {
        let categories = ((try? context.fetch(FetchDescriptor<Category>())) ?? []).filter { $0.bookId == bookId }
        var active: [String: Category] = [:]
        for category in categories where category.kind == kind && category.deletedAt == nil {
            active[category.name] = category
        }
        guard !active.isEmpty else { return }

        let txns = ((try? context.fetch(FetchDescriptor<Txn>())) ?? []).filter { $0.bookId == bookId }
        var changed = false
        for (oldName, newName) in merges.sorted(by: { $0.key < $1.key }) {
            guard oldName != newName, let old = active[oldName] else { continue }
            let target: Category
            if let existing = active[newName] {
                target = existing
            } else if let seed = seeds.first(where: { $0.name == newName }) {
                let created = Category(
                    bookId: bookId,
                    name: seed.name,
                    kind: kind,
                    iconEmoji: seed.emoji,
                    colorHex: seed.colorHex,
                    sortOrder: old.sortOrder
                )
                context.insert(created)
                active[newName] = created
                target = created
            } else {
                continue
            }
            let oldId = old.id
            let targetId = target.id
            for txn in txns where txn.categoryId == oldId {
                txn.categoryId = targetId
                txn.updatedAt = Date()
            }
            old.deletedAt = Date()
            old.updatedAt = Date()
            active[oldName] = nil
            changed = true
        }
        if changed {
            PersistenceGuard.save(context, "合并分类")
        }
    }
}
