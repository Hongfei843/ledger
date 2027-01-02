import Foundation
import SwiftData

/// 首次启动与升级时的内置数据。
/// 分类 v14（docs/49 §10.2 拍板锁定）：30 个支出一级 + 11 个收入一级；
/// 「报销」改为记一笔独立开关（isReimbursable / claimId），不再作为分类；「转账」分类移出（个人转账消费归人情往来）。
enum SeedData {
    struct CategorySeed {
        let name: String
        let emoji: String
        /// 分类主题色：同时用于分类图标底衬、环形图、排行条、月报分类色。
        /// 41 个分类（30 支出 + 11 收入）两两不同，6 位大写 hex 不带 `#`。
        let colorHex: String
    }

    private static let versionKey = "seed.categories.version"
    /// 14：分类体系 v14（docs/49 §10.2，2026-12-31 用户拍板锁定）。
    /// 30 支出 + 11 收入；移除「报销」「转账」两个非消费分类；
    /// 「交通」拆为 交通出行 / 养车用车，「通讯」拆为 话费 / 宽带网络，
    /// 「服饰鞋包」拆出 美妆护肤，「数码」拆出 家用电器，新增「烟酒」。
    static let currentVersion = 14

    /// 已经写进 UserDefaults 的种子版本（升级自检用）。
    static var storedVersion: Int { UserDefaults.standard.integer(forKey: versionKey) }

    /// 支出分类：严格按 docs/49 §10.2 表顺序 30 个（sortOrder 0..29）。
    /// 一级是统计与环形图的粒度；默认固定 sortOrder 顺序养肌肉记忆（用户也可在分类管理里切常用前置或手动排序）。
    static let expenseCategories: [CategorySeed] = [
        CategorySeed(name: "餐饮", emoji: "🍜", colorHex: "B4644A"),
        CategorySeed(name: "烟酒", emoji: "🚬", colorHex: "7A4E3E"),
        CategorySeed(name: "日用", emoji: "🧻", colorHex: "7E8B54"),
        CategorySeed(name: "服饰鞋包", emoji: "👕", colorHex: "A8768C"),
        CategorySeed(name: "美妆护肤", emoji: "💄", colorHex: "C24E78"),
        CategorySeed(name: "数码", emoji: "💻", colorHex: "6E7FA8"),
        CategorySeed(name: "家用电器", emoji: "🔌", colorHex: "366E96"),
        CategorySeed(name: "购物", emoji: "🛍️", colorHex: "B9855E"),
        CategorySeed(name: "交通出行", emoji: "🚇", colorHex: "5B7C99"),
        CategorySeed(name: "养车用车", emoji: "⛽", colorHex: "8C6239"),
        CategorySeed(name: "居住", emoji: "🏠", colorHex: "9C8467"),
        CategorySeed(name: "水费", emoji: "💧", colorHex: "4F86A6"),
        CategorySeed(name: "电费", emoji: "⚡", colorHex: "B58A2E"),
        CategorySeed(name: "燃气费", emoji: "🔥", colorHex: "B06A4A"),
        CategorySeed(name: "话费", emoji: "📱", colorHex: "5E8A82"),
        CategorySeed(name: "宽带网络", emoji: "🌐", colorHex: "2F7E8C"),
        CategorySeed(name: "软件订阅", emoji: "🔔", colorHex: "7B6E8A"),
        CategorySeed(name: "医疗", emoji: "💊", colorHex: "B07C7C"),
        CategorySeed(name: "娱乐", emoji: "🎮", colorHex: "8A6FA8"),
        CategorySeed(name: "运动", emoji: "🏃", colorHex: "4F8F7A"),
        CategorySeed(name: "旅行", emoji: "✈️", colorHex: "4E8FA8"),
        CategorySeed(name: "教育", emoji: "📚", colorHex: "4F7C8B"),
        CategorySeed(name: "人情往来", emoji: "🎁", colorHex: "B57491"),
        CategorySeed(name: "生活服务", emoji: "✂️", colorHex: "8E6F8F"),
        CategorySeed(name: "保险", emoji: "🛡️", colorHex: "5A8A78"),
        CategorySeed(name: "金融", emoji: "💳", colorHex: "6F757F"),
        CategorySeed(name: "闲置", emoji: "♻️", colorHex: "6F8B7A"),
        CategorySeed(name: "宠物", emoji: "🐱", colorHex: "8C7B45"),
        CategorySeed(name: "母婴", emoji: "🍼", colorHex: "C08A96"),
        CategorySeed(name: "其他", emoji: "📦", colorHex: "8E8E93")
    ]

    /// 旧分类名 → 新分类名（一对一兜底合并表，含 v10–v13 历史旧名）。名字是唯一可靠的识别键：
    /// 约束：旧名不能再出现在 v14 seed 里；target 必须是 v14 seed 里的支出分类；不允许链式合并（A→B、B→C）。
    /// 注意：「服饰鞋包」「数码」本身就是 v14 seed（同名保留类），不能作为本表 key，
    /// 它们拆出美妆/家电的按词分流由 `CategoryMigrationV14` 处理；
    /// 「交通 / 通讯 / 报销 / 报销差额 / 转账」也先由 `CategoryMigrationV14` 按明细关键词分流并软删，
    /// 这里列出的 target 只是 `topUpCategories` 单独被调用时的安全兜底落点，且全部指向 v14 seed。
    static let categoryMerges: [String: String] = [
        // v12/v13 一级名 → v14 一级名
        "日用买菜": "日用",
        "服饰美容": "服饰鞋包",
        "休闲娱乐": "娱乐",
        "运动健身": "运动",
        "水电燃气": "水费",
        "水电": "水费",
        "装修家居": "居住",
        "居家维修": "居住",
        "维修": "居住",
        "装修": "居住",
        "家居": "居住",
        "家电": "家用电器",
        // 更早版本（v10/v11 及导入遗留）的历史旧名
        "买菜": "餐饮",
        "服饰": "服饰鞋包",
        "美妆": "美妆护肤",
        "订阅": "软件订阅",
        "订阅服务": "软件订阅",
        "加油": "养车用车",
        "加油充电": "养车用车",
        "打车": "交通出行",
        "房租": "居住",
        "物业费": "居住",
        "宽带": "宽带网络",
        "读书": "教育",
        "文具": "教育",
        "学习": "教育",
        "书籍": "教育",
        "人情": "人情往来",
        "住宿": "旅行",
        "家政": "生活服务",
        "金融费用": "金融",
        // 旧一对多与已下线分类的兜底落点（正常升级先经 CategoryMigrationV14 关键词分流，不会走到盲并）
        "交通": "交通出行",
        "通讯": "话费",
        "报销": "其他",
        "报销差额": "其他",
        "转账": "人情往来"
    ]

    /// 旧收入分类 → 新收入分类（收入 11 项在 v14 保持不变）。只作用于 `kind == .income` 分类。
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

    /// 历史二级标签名全集（v10–v13 所有 `subcategoryHints` 的 `.name` 冻结存档，共 64 个）。
    /// 二级前缀已不再写入新备注，但存量历史备注（「午餐 · 盒饭」「咖啡奶茶 · 拿铁」「差额 · …」等）
    /// 继续靠这份全集识别与剥离，展示时渲染成胶囊，绝不强改历史备注原文。
    static let legacySubcategoryTagNames: Set<String> = [
        "书籍", "买药", "买菜生鲜", "二手交易", "会员订阅", "住宿",
        "体检齿科", "保费", "停车过路", "健身", "公共交通", "共享单车",
        "养车用车", "加油充电", "午餐", "取暖", "口粮医疗", "咖啡奶茶",
        "外卖", "夜宵", "奶粉尿布", "家居维修", "家政", "宽带流量",
        "差额", "平台服务", "影音演出", "快递", "房租", "手续费利息",
        "打车", "投资理财", "日用消耗", "早餐", "晚餐", "服饰",
        "机票", "杂项", "水费", "洗衣", "游戏", "燃气费",
        "物业", "球类", "理发", "电费", "硬件", "红包礼金",
        "网购", "罚息", "美妆护肤", "聚会", "话费", "课程",
        "超市", "转账", "软件服务", "运动训练", "还款", "送礼",
        "配件", "门票", "门诊", "鞋靴"
    ]

    /// 一级分类 → 关键词提示（key 全部为 v14 一级支出分类名）。
    /// v14 起二级不再单独建类、也不再往新备注写前缀；这些细分关键词转职为一级下的识别提示，
    /// 供导入归类、详情细读提示等只读匹配使用。
    static let subcategoryHints: [String: [(keywords: [String], name: String)]] = [
        "餐饮": [
            (["早餐", "包子", "豆浆", "油条"], "早餐"),
            (["午餐", "午饭", "快餐", "盒饭"], "午餐"),
            (["晚餐", "晚饭"], "晚餐"),
            (["夜宵", "烧烤", "小龙虾"], "夜宵"),
            (["咖啡", "奶茶", "星巴克", "瑞幸", "喜茶", "蜜雪"], "咖啡奶茶"),
            (["外卖", "美团", "饿了么"], "外卖"),
            (["买菜", "菜市场", "生鲜", "水果", "菜篮子", "农贸", "盒马鲜生"], "买菜生鲜")
        ],
        "烟酒": [
            (["香烟", "卷烟", "电子烟", "白酒", "啤酒", "红酒", "葡萄酒", "烟酒"], "烟酒")
        ],
        "日用": [
            (["超市", "盒马", "永辉", "沃尔玛", "便利店", "购物广场"], "超市"),
            (["纸巾", "洗衣液", "洗护", "清洁", "日用品", "五金", "洗发水", "牙膏"], "日用消耗")
        ],
        "服饰鞋包": [
            (["衣服", "服饰", "上衣", "T恤", "裤", "裙", "箱包", "帽子", "外套"], "服饰"),
            (["鞋", "靴", "运动鞋", "皮鞋", "拖鞋"], "鞋靴")
        ],
        "美妆护肤": [
            (["化妆品", "美妆", "彩妆", "口红", "眼影", "粉底", "卸妆", "护肤", "面膜", "水乳", "精华", "面霜", "防晒", "香水"], "美妆护肤")
        ],
        "数码": [
            (["手机", "电脑", "笔记本", "平板", "键盘", "鼠标"], "硬件"),
            (["耳机", "相机", "显示器", "充电器", "充电宝", "数据线"], "配件")
        ],
        "家用电器": [
            (["冰箱", "洗衣机", "空调", "电视", "电饭煲", "家电", "微波炉", "热水器", "油烟机"], "家用电器")
        ],
        "交通出行": [
            (["地铁", "公交", "公交卡", "乘车码"], "公共交通"),
            (["滴滴", "打车", "出租", "网约车", "快车"], "打车"),
            (["高铁", "火车", "动车", "12306", "车票"], "火车高铁"),
            (["共享单车", "哈啰", "青桔"], "共享单车")
        ],
        "养车用车": [
            (["加油", "中石化", "中石油", "充电桩", "油费", "充电费"], "加油充电"),
            (["停车", "高速", "ETC", "过路", "速通", "路桥"], "停车过路"),
            (["保养", "洗车", "玻璃水", "汽车", "养车", "换胎"], "养车用车")
        ],
        "居住": [
            (["房租", "租金", "房东"], "房租"),
            (["物业", "物业费"], "物业"),
            (["取暖", "暖气"], "取暖"),
            (["装修", "建材", "家具", "窗帘", "换锁", "家居"], "家居维修")
        ],
        "水费": [
            (["水费", "自来水", "水业", "供水"], "水费")
        ],
        "电费": [
            (["电费", "国网", "电网", "网上国网"], "电费")
        ],
        "燃气费": [
            (["燃气", "天然气", "煤气"], "燃气费")
        ],
        "话费": [
            (["话费", "流量", "手机充值", "中国移动", "中国联通", "中国电信", "套餐月租", "流量卡"], "话费")
        ],
        "宽带网络": [
            (["宽带", "光纤", "网络专线", "宽带包年", "专线"], "宽带网络")
        ],
        "购物": [
            (["淘宝", "天猫", "京东", "拼多多", "抖音"], "网购"),
            (["百货", "商城", "闪购"], "杂项")
        ],
        "软件订阅": [
            (["会员", "订阅", "视频", "音乐", "云服务", "iCloud", "App Store"], "会员订阅"),
            (["API", "api", "DeepSeek", "deepseek", "豆包", "服务器", "域名", "证书", "自签", "VPS"], "软件服务")
        ],
        "娱乐": [
            (["电影", "影院", "演出", "话剧", "演唱会"], "影音演出"),
            (["游戏", "Steam", "充值", "网吧"], "游戏"),
            (["KTV", "酒吧", "桌游", "剧本杀", "聚会"], "聚会")
        ],
        "运动": [
            (["健身", "私教", "健身房"], "健身"),
            (["羽毛球", "篮球", "足球", "网球", "乒乓", "球馆", "球场"], "球类"),
            (["游泳", "跑步", "马拉松", "骑行", "瑜伽", "徒步"], "运动训练")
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
        ]
    ]

    /// 全部分类的二级标签名（冻结历史全集 ∪ 当前提示名），用于从旧备注里识别「二级 · 备注」写法。
    static var allSubcategoryNames: Set<String> {
        legacySubcategoryTagNames.union(Set(subcategoryHints.values.flatMap { hints in hints.map(\.name) }))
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

    /// 幂等：首次建库直接建 v14（30 支出 + 11 收入）并写版本号 14；
    /// 老库升级（storedVersion < 14）先写迁移前安全备份，再走一对多分流 + 一对一合并 + 补齐 + 去重，
    /// 全部原子保存成功后才写 `seed.categories.version = 14`；任一步失败立即中止，下次启动重试。
    static func bootstrapIfNeeded(context: ModelContext) {
        let books: [Book]
        do {
            books = try context.fetch(FetchDescriptor<Book>())
        } catch {
            print("[SeedData] 读取账本失败，本次种子引导中止：\(error.localizedDescription)")
            return
        }

        if books.isEmpty {
            if createDefaultData(context: context) {
                UserDefaults.standard.set(currentVersion, forKey: versionKey)
            }
            return
        }

        let defaults = UserDefaults.standard
        let storedVersion = defaults.integer(forKey: versionKey)
        let activeBooks = books.filter { $0.deletedAt == nil }

        if storedVersion < currentVersion {
            do {
                _ = try CategoryMigrationV14.performMigration(context: context, books: activeBooks)
                defaults.set(currentVersion, forKey: versionKey)
                ensureCurrentBook(context: context)
            } catch {
                // 备份失败 / fetch 失败 / 保存失败：不升级版本号，下次启动自动重试（分流与合并本身幂等）。
                print("[SeedData] v14 分类迁移未完成，保留版本号 \(storedVersion) 待下次重试：\(error.localizedDescription)")
            }
            return
        }

        // 版本号已是最新：只给「没有任何未软删分类」的账本补齐初始化分类（软删不算已有，归档未软删仍算已有防重复复活）。
        let existing: [Category]
        do {
            existing = try context.fetch(FetchDescriptor<Category>())
        } catch {
            print("[SeedData] 读取分类失败，本次补齐中止：\(error.localizedDescription)")
            return
        }
        let booksWithCategories = Set(existing.filter { $0.deletedAt == nil }.map(\.bookId))
        let missingBooks = activeBooks.filter { !booksWithCategories.contains($0.id) }
        guard !missingBooks.isEmpty else { return }
        do {
            for book in missingBooks {
                _ = try topUpCategories(context: context, bookId: book.id, saveImmediately: false)
            }
            if PersistenceGuard.save(context, "补齐账本默认分类") {
                defaults.set(currentVersion, forKey: versionKey)
            }
        } catch {
            context.rollback()
            print("[SeedData] 补齐账本默认分类失败已回滚：\(error.localizedDescription)")
        }
    }

    @discardableResult
    private static func createDefaultData(context: ModelContext) -> Bool {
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

        guard PersistenceGuard.save(context, "写入默认数据") else { return false }
        ensureCurrentBook(context: context)
        return true
    }

    /// 仅在首次进入初始引导前、或「初始化数据」刚完成种子重建后调用：
    /// 按种子精确指纹（名称/类型/bankId/图标/sortOrder 全匹配且无流水引用、无尾号、期初 0）软删三个预建占位账户，
    /// 绝不误删用户自建或引导中勾建的同名账户，也不进物理硬删。`bootstrapIfNeeded` 默认行为不变以兼容既有调用方。
    static func removeDefaultPlaceholderAccounts(context: ModelContext) {
        let seedFingerprints: [(name: String, type: AccountType, bankId: String, icon: String, order: Int)] = [
            ("现金", .cash, "cash", "💵", 0),
            ("储蓄卡", .debit, "other", "🏦", 1),
            ("信用卡", .credit, "other", "💳", 2)
        ]
        let allTxns = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        var usedIds = Set<UUID>()
        for t in allTxns {
            usedIds.insert(t.accountId)
            if let c = t.counterAccountId { usedIds.insert(c) }
        }
        let allAccounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let now = Date()
        var removed = false
        for acc in allAccounts where acc.deletedAt == nil {
            guard let spec = seedFingerprints.first(where: { $0.name == acc.name && $0.type == acc.type }) else { continue }
            guard acc.bankId == spec.bankId,
                  acc.iconEmoji == spec.icon,
                  acc.sortOrder == spec.order,
                  acc.institution == nil,
                  !acc.isArchived,
                  acc.openingBalanceMinor == 0,
                  !usedIds.contains(acc.id),
                  (acc.cardTail ?? "").isEmpty else { continue }
            acc.deletedAt = now
            acc.updatedAt = now
            removed = true
        }
        if removed {
            _ = PersistenceGuard.save(context, "移除引导占位账户")
        }
    }

    /// 保证「当前账本」一定有值：没有就取第一个未删除的账本。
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
                defaultReimbursable: seed.name == "交通出行" || seed.name == "旅行"
            )
            context.insert(category)
        }
    }

    /// 新建账本后立即补齐默认分类，不让用户面对无法分类的空白记账页。
    static func seedCategoriesIfNeeded(context: ModelContext, bookId: UUID) {
        do {
            _ = try topUpCategories(context: context, bookId: bookId, saveImmediately: true)
        } catch {
            context.rollback()
            print("[SeedData] seedCategoriesIfNeeded 失败已回滚：\(error.localizedDescription)")
        }
    }

    /// 老用户升级/补账本的统一补齐：先跑一对一合并（可选），再补颜色/图标/缺失 v14 分类，最后按参数决定是否立即保存。
    /// fetch 失败抛错绝不按空数组继续；调用方在抛错时负责 rollback（或随后统一保存成功才生效）。
    @discardableResult
    static func topUpCategories(
        context: ModelContext,
        bookId: UUID,
        saveImmediately: Bool,
        mergeLegacy: Bool = true
    ) throws -> Bool {
        if mergeLegacy {
            try mergeLegacyCategories(context: context, bookId: bookId, saveImmediately: saveImmediately)
        }
        let existing = try context.fetch(FetchDescriptor<Category>()).filter { $0.bookId == bookId }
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
        // 1b) 再补图标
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
        var order = (existing.filter { $0.kind == .expense }.map { $0.sortOrder }.max() ?? -1) + 1
        for seed in expenseCategories where !existingExpense.contains(seed.name) {
            let category = Category(
                bookId: bookId,
                name: seed.name,
                kind: .expense,
                iconEmoji: seed.emoji,
                colorHex: seed.colorHex,
                sortOrder: order,
                defaultReimbursable: seed.name == "交通出行" || seed.name == "旅行"
            )
            context.insert(category)
            order += 1
        }

        order = (existing.filter { $0.kind == .income }.map { $0.sortOrder }.max() ?? -1) + 1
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

        guard saveImmediately else { return true }
        if PersistenceGuard.save(context, "写入默认数据") {
            return true
        }
        throw SeedDataError.saveFailed
    }

    private enum SeedDataError: Error {
        case saveFailed
    }

    /// 一对一合并（`categoryMerges` 支出 + `incomeMerges` 收入）：只认表里写死的旧 seed 名与对应 kind，自建分类不误并。
    private static func mergeLegacyCategories(
        context: ModelContext,
        bookId: UUID,
        saveImmediately: Bool
    ) throws {
        try mergeCategories(
            context: context,
            bookId: bookId,
            kind: .expense,
            merges: categoryMerges,
            seeds: expenseCategories,
            saveImmediately: saveImmediately
        )
        try mergeCategories(
            context: context,
            bookId: bookId,
            kind: .income,
            merges: incomeMerges,
            seeds: incomeCategories,
            saveImmediately: saveImmediately
        )
    }

    /// 按 kind 合并旧分类：流水改挂用 id 比较（不查名字），历史条目一条不丢，旧分类只软删不物理删。
    private static func mergeCategories(
        context: ModelContext,
        bookId: UUID,
        kind: CategoryKind,
        merges: [String: String],
        seeds: [CategorySeed],
        saveImmediately: Bool
    ) throws {
        let categories = try context.fetch(FetchDescriptor<Category>()).filter { $0.bookId == bookId }
        var active: [String: Category] = [:]
        for category in categories where category.kind == kind && category.deletedAt == nil {
            active[category.name] = category
        }
        guard !active.isEmpty else { return }

        let txns = try context.fetch(FetchDescriptor<Txn>()).filter { $0.bookId == bookId }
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
                    sortOrder: old.sortOrder,
                    defaultReimbursable: seed.name == "交通出行" || seed.name == "旅行"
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
        if changed && saveImmediately {
            if PersistenceGuard.save(context, "合并分类") {
                return
            }
            throw SeedDataError.saveFailed
        }
    }
}
