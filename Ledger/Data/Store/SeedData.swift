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
    /// 8：补齐分类主题色 + 扩充到 39 支出 / 11 收入（2026-11-29）
    static let currentVersion = 8

    /// 支出分类：39 个，按「日常先、结构后」排序。
    /// 扩充原则（用户 2026-11-29 要求）：只加真有区分度的，不加「餐饮 / 零食 / 奶茶」这类互相重叠的凑数项。
    static let expenseCategories: [CategorySeed] = [
        CategorySeed(name: "餐饮", emoji: "🍜", colorHex: "B4644A"),
        CategorySeed(name: "交通", emoji: "🚇", colorHex: "5B7C99"),
        CategorySeed(name: "打车", emoji: "🚕", colorHex: "6A8BA3"),
        CategorySeed(name: "加油", emoji: "⛽️", colorHex: "B7863F"),
        CategorySeed(name: "购物", emoji: "🛍️", colorHex: "A8768C"),
        CategorySeed(name: "服饰", emoji: "👕", colorHex: "9B6B8A"),
        CategorySeed(name: "美妆", emoji: "💄", colorHex: "C2868E"),
        CategorySeed(name: "日用", emoji: "🧻", colorHex: "7E8B54"),
        CategorySeed(name: "数码", emoji: "💻", colorHex: "55708C"),
        CategorySeed(name: "家电", emoji: "📺", colorHex: "6C7F8E"),
        CategorySeed(name: "居住", emoji: "🏠", colorHex: "9C8467"),
        CategorySeed(name: "房租", emoji: "🔑", colorHex: "A9673C"),
        CategorySeed(name: "水费", emoji: "🚰", colorHex: "5A6E9B"),
        CategorySeed(name: "电费", emoji: "⚡", colorHex: "B08A3E"),
        CategorySeed(name: "燃气费", emoji: "🔥", colorHex: "C0703F"),
        CategorySeed(name: "物业费", emoji: "🏢", colorHex: "6E7A85"),
        CategorySeed(name: "维修", emoji: "🔧", colorHex: "7A7F86"),
        CategorySeed(name: "家政", emoji: "🧹", colorHex: "7F8E7A"),
        CategorySeed(name: "通讯", emoji: "📱", colorHex: "5E8A82"),
        CategorySeed(name: "娱乐", emoji: "🎮", colorHex: "8A6FA8"),
        CategorySeed(name: "医疗", emoji: "💊", colorHex: "B07C7C"),
        CategorySeed(name: "教育", emoji: "📚", colorHex: "4F7C8B"),
        CategorySeed(name: "书籍", emoji: "📖", colorHex: "8A7B5C"),
        CategorySeed(name: "人情", emoji: "🎁", colorHex: "B57491"),
        CategorySeed(name: "旅行", emoji: "✈️", colorHex: "4E8FA8"),
        CategorySeed(name: "住宿", emoji: "🏨", colorHex: "5E7A8F"),
        CategorySeed(name: "宠物", emoji: "🐱", colorHex: "8C7B45"),
        CategorySeed(name: "母婴", emoji: "🍼", colorHex: "C08A96"),
        CategorySeed(name: "订阅服务", emoji: "🔔", colorHex: "7B6E8A"),
        CategorySeed(name: "运动健身", emoji: "🏃", colorHex: "52715C"),
        CategorySeed(name: "快递", emoji: "📦", colorHex: "8B7E6E"),
        CategorySeed(name: "捐款", emoji: "🤝", colorHex: "7A8B6A"),
        CategorySeed(name: "利息支出", emoji: "🏦", colorHex: "8A6F5C"),
        CategorySeed(name: "手续费", emoji: "🧾", colorHex: "7D8189"),
        CategorySeed(name: "保险", emoji: "🛡️", colorHex: "5A8A78"),
        CategorySeed(name: "税费", emoji: "📊", colorHex: "8A7A5C"),
        CategorySeed(name: "理发", emoji: "💈", colorHex: "8E6F8F"),
        CategorySeed(name: "报销差额", emoji: "📎", colorHex: "9AA39E"),
        CategorySeed(name: "其他", emoji: "📦", colorHex: "8E8E93")
    ]

    static let incomeCategories: [CategorySeed] = [
        CategorySeed(name: "工资", emoji: "💰", colorHex: "4F7C6B"),
        CategorySeed(name: "奖金", emoji: "🏆", colorHex: "B08A3E"),
        CategorySeed(name: "兼职", emoji: "💼", colorHex: "5B7C99"),
        CategorySeed(name: "报销收入", emoji: "🧾", colorHex: "6E8A9B"),
        CategorySeed(name: "投资收益", emoji: "📈", colorHex: "52715C"),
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
}
