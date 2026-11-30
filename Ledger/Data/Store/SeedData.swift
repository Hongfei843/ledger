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
    /// 9：分类体系重做（2026-11-30）——39 → 26 支出，按「餐饮 / 居家 / 生活 / 财务」四段排序，
    /// 低频小额与语义重叠的旧分类按 `categoryMerges` 合并，历史条目改挂到新分类。
    static let currentVersion = 9

    /// 支出分类：26 个。原则（用户 2026-11-30）：一个分类要能被一句话说清；
    /// 低频小额不单独占位（理发→生活服务、快递→购物）；语义重叠一律合并（维修+家政、水电燃气三项、教育+书籍、利息+手续费+税费）。
    static let expenseCategories: [CategorySeed] = [
        CategorySeed(name: "餐饮", emoji: "🍜", colorHex: "B4644A"),
        CategorySeed(name: "买菜", emoji: "🥬", colorHex: "6E8B5B"),
        CategorySeed(name: "日用", emoji: "🧻", colorHex: "7E8B54"),
        CategorySeed(name: "交通", emoji: "🚇", colorHex: "5B7C99"),
        CategorySeed(name: "打车", emoji: "🚕", colorHex: "6A8BA3"),
        CategorySeed(name: "加油充电", emoji: "⛽️", colorHex: "B7863F"),
        CategorySeed(name: "房租", emoji: "🏠", colorHex: "9C8467"),
        CategorySeed(name: "水电燃气", emoji: "💡", colorHex: "5A6E9B"),
        CategorySeed(name: "居家维修", emoji: "🔧", colorHex: "7A7F86"),
        CategorySeed(name: "通讯", emoji: "📱", colorHex: "5E8A82"),
        CategorySeed(name: "购物", emoji: "🛍️", colorHex: "A8768C"),
        CategorySeed(name: "娱乐", emoji: "🎮", colorHex: "8A6FA8"),
        CategorySeed(name: "订阅服务", emoji: "🔔", colorHex: "7B6E8A"),
        CategorySeed(name: "运动健身", emoji: "🏃", colorHex: "52715C"),
        CategorySeed(name: "医疗", emoji: "💊", colorHex: "B07C7C"),
        CategorySeed(name: "学习", emoji: "📚", colorHex: "4F7C8B"),
        CategorySeed(name: "旅行", emoji: "✈️", colorHex: "4E8FA8"),
        CategorySeed(name: "人情", emoji: "🎁", colorHex: "B57491"),
        CategorySeed(name: "宠物", emoji: "🐱", colorHex: "8C7B45"),
        CategorySeed(name: "母婴", emoji: "🍼", colorHex: "C08A96"),
        CategorySeed(name: "保险", emoji: "🛡️", colorHex: "5A8A78"),
        CategorySeed(name: "金融费用", emoji: "💳", colorHex: "6F757F"),
        CategorySeed(name: "生活服务", emoji: "✂️", colorHex: "8E6F8F"),
        CategorySeed(name: "捐款", emoji: "🤝", colorHex: "78996E"),
        CategorySeed(name: "报销差额", emoji: "📎", colorHex: "9AA39E"),
        CategorySeed(name: "其他", emoji: "📦", colorHex: "8E8E93")
    ]

    /// 旧分类名 → 新分类名（v9 合并表）。名字是唯一可靠的识别键：
    /// 旧类被软删，历史流水改挂到新类，统计口径与环形图颜色都不跳。
    static let categoryMerges: [String: String] = [
        "居住": "房租",
        "物业费": "房租",
        "水费": "水电燃气",
        "电费": "水电燃气",
        "燃气费": "水电燃气",
        "维修": "居家维修",
        "家政": "居家维修",
        "服饰": "购物",
        "美妆": "购物",
        "数码": "购物",
        "家电": "购物",
        "快递": "购物",
        "教育": "学习",
        "书籍": "学习",
        "住宿": "旅行",
        "利息支出": "金融费用",
        "手续费": "金融费用",
        "税费": "金融费用",
        "理发": "生活服务",
        "加油": "加油充电"
    ]

    static let incomeCategories: [CategorySeed] = [
        CategorySeed(name: "工资", emoji: "💰", colorHex: "4F7C6B"),
        CategorySeed(name: "奖金", emoji: "🏆", colorHex: "B08A3E"),
        CategorySeed(name: "兼职", emoji: "💼", colorHex: "6389A6"),
        CategorySeed(name: "报销收入", emoji: "🧾", colorHex: "6E8A9B"),
        CategorySeed(name: "投资收益", emoji: "📈", colorHex: "4E6D63"),
        CategorySeed(name: "分红", emoji: "🍰", colorHex: "A97C3F"),
        CategorySeed(name: "利息收入", emoji: "🏦", colorHex: "8A7A5C"),
        CategorySeed(name: "红包", emoji: "🧧", colorHex: "C0605A"),
        CategorySeed(name: "退款", emoji: "↩️", colorHex: "6E7A85"),
        CategorySeed(name: "卖闲置", emoji: "🏷️", colorHex: "7A8B6A"),
        CategorySeed(name: "其他", emoji: "📦", colorHex: "7D8189")
    ]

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
        guard storedVersion < currentVersion else { return }

        for book in books where book.deletedAt == nil {
            topUpCategories(context: context, bookId: book.id)
        }
        UserDefaults.standard.set(currentVersion, forKey: versionKey)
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
        let categories = ((try? context.fetch(FetchDescriptor<Category>())) ?? []).filter { $0.bookId == bookId }
        var active: [String: Category] = [:]
        for category in categories where category.kind == .expense && category.deletedAt == nil {
            active[category.name] = category
        }
        guard !active.isEmpty else { return }

        let txns = ((try? context.fetch(FetchDescriptor<Txn>())) ?? []).filter { $0.bookId == bookId }
        var changed = false
        for (oldName, newName) in categoryMerges.sorted(by: { $0.key < $1.key }) {
            guard oldName != newName, let old = active[oldName] else { continue }
            let target: Category
            if let existing = active[newName] {
                target = existing
            } else if let seed = expenseCategories.first(where: { $0.name == newName }) {
                let created = Category(
                    bookId: bookId,
                    name: seed.name,
                    kind: .expense,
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
