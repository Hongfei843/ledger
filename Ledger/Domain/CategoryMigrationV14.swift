import Foundation
import SwiftData

/// v14 分类迁移错误：任何一步失败都会中止迁移且不写种子版本号。
enum CategoryMigrationError: LocalizedError {
    case fetchFailed
    case saveFailed

    var errorDescription: String? {
        switch self {
        case .fetchFailed: return "迁移读取数据库失败，已中止"
        case .saveFailed: return "迁移结果保存失败，已回滚"
        }
    }
}

/// v14 迁移结果摘要（仅统计本次实际发生的变化，便于幂等与守恒验证）。
struct CategoryMigrationReport {
    let backupURL: URL?
    let createdCategoryCount: Int
    let retiredCategoryCount: Int
    let rehungTxnCount: Int
    let mergedDuplicateCount: Int
    let didSave: Bool

    init(
        backupURL: URL? = nil,
        createdCategoryCount: Int = 0,
        retiredCategoryCount: Int = 0,
        rehungTxnCount: Int = 0,
        mergedDuplicateCount: Int = 0,
        didSave: Bool = false
    ) {
        self.backupURL = backupURL
        self.createdCategoryCount = createdCategoryCount
        self.retiredCategoryCount = retiredCategoryCount
        self.rehungTxnCount = rehungTxnCount
        self.mergedDuplicateCount = mergedDuplicateCount
        self.didSave = didSave
    }

    /// 是否发生了分类结构或流水挂载变化（第二次幂等执行时应为 false）。
    var didChange: Bool {
        createdCategoryCount > 0 || retiredCategoryCount > 0 || rehungTxnCount > 0 || mergedDuplicateCount > 0
    }
}

/// docs/49 §10.2 分类 v14：一对多关键词分流 + 迁移安全执行器。
///
/// 铁律：
/// - 动任何模型前先调 `BackupService.writeMigrationSafetyBackup`，备份失败抛错，绝不动库；
/// - 只改流水 `categoryId` 与 `updatedAt`（旧分类只软删 `deletedAt` 不物理删），
///   **绝不改** `amountMinor`、`isReimbursable`、`claimId`、`type`/`typeRaw`；
/// - 重挂目标一律是本账本「未软删且未归档」且 kind 与流水匹配的分类（.transfer 流水 categoryId 置 nil）；
/// - 迁移结果一次原子保存成功后才返回 `didSave = true`，由调用方写种子版本号。
enum CategoryMigrationV14 {
    /// 需要按明细关键词分流并整体退役（软删）的旧支出一级分类名。
    static let retiredExpenseNames: Set<String> = ["通讯", "交通", "报销", "报销差额", "转账"]

    /// 一对多拆分涉及的旧一级名全集（其中「服饰鞋包」「数码」为 v14 同名保留类，只分流不软删）。
    static let oneToManyLegacyNames: [String] = ["通讯", "交通", "服饰鞋包", "数码", "报销", "报销差额", "转账"]

    // 所有关键词长度均 ≥ 2（RuleEngineHub.keywordMatches 忽略单字词），ASCII 词自带边界检查
    private static let broadbandWords = ["宽带", "光纤", "网络专线", "宽带包年"]
    private static let carWords = [
        "加油", "油费", "停车", "洗车", "保养", "过路", "高速", "充电桩", "etc",
        "充电费", "汽车充电", "换胎", "汽车维修", "玻璃水"
    ]
    private static let beautyWords = ["美妆", "护肤", "面膜", "口红", "化妆", "香水", "精华", "彩妆"]
    private static let applianceWords = ["冰箱", "洗衣机", "空调", "电视", "电饭煲", "家电", "微波炉", "热水器", "油烟机"]

    /// 一对多关键词分流纯函数：输入旧一级分类名 + 流水类型 raw + 备注 + 商家，返回 v14 目标一级分类名。
    /// 先剥掉历史「二级标签 · 」前缀再匹配，避免旧标签词污染分流方向；匹配走 `RuleEngineHub.keywordMatches`
    /// （≥2 字、全半角与大小写归一、ASCII 边界），不会把英文 fetch/sketch 误认成 etc。
    static func targetCategoryName(
        forLegacyName legacyName: String,
        txnTypeRaw: String = TxnType.expense.rawValue,
        note: String? = nil,
        payee: String? = nil
    ) -> String {
        let name = legacyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = SeedData.strippingSubcategoryTag(note)
        let text = [payee, cleanNote].compactMap { $0 }.joined(separator: " ")

        func matches(_ keywords: [String]) -> Bool {
            for keyword in keywords where RuleEngineHub.keywordMatches(keyword, in: text) {
                return true
            }
            return false
        }

        switch name {
        case "通讯":
            return matches(broadbandWords) ? "宽带网络" : "话费"
        case "交通":
            return matches(carWords) ? "养车用车" : "交通出行"
        case "服饰鞋包":
            return matches(beautyWords) ? "美妆护肤" : "服饰鞋包"
        case "数码":
            return matches(applianceWords) ? "家用电器" : "数码"
        case "报销", "报销差额":
            // 优先复用四类拆分词库，再按常见报销用途归并，匹配不到兜底「其他」。
            if matches(broadbandWords) { return "宽带网络" }
            if matches(carWords) { return "养车用车" }
            if matches(beautyWords) { return "美妆护肤" }
            if matches(applianceWords) { return "家用电器" }
            if matches(["打车", "滴滴", "出租", "网约车", "地铁", "公交", "火车", "高铁", "动车", "12306"]) {
                return "交通出行"
            }
            if matches(["机票", "航班", "酒店", "民宿", "住宿"]) { return "旅行" }
            if matches(["话费", "流量充值", "手机充值", "手机话费"]) { return "话费" }
            if matches(["餐费", "餐饮", "午餐", "晚餐", "早餐", "快餐", "正餐", "外卖", "咖啡", "奶茶", "茶歇", "宴请", "食品", "聚餐"]) {
                return "餐饮"
            }
            if matches(["办公", "文具", "打印", "耗材", "纸品", "超市"]) { return "日用" }
            return "其他"
        case "转账":
            // 个人转账支出按拍板归「人情往来」；.transfer 类型流水置 nil categoryId 由执行器处理。
            return "人情往来"
        default:
            if let merged = SeedData.categoryMerges[name] {
                return merged
            }
            if SeedData.expenseCategories.contains(where: { $0.name == name })
                || SeedData.incomeCategories.contains(where: { $0.name == name }) {
                return name
            }
            return "其他"
        }
    }

    /// 执行 v14 迁移（含迁移前安全备份；自带原子保存，失败抛错并回滚未保存改动）。
    /// - Parameters:
    ///   - context: 目标 ModelContext（同步非隔离）
    ///   - books: 要迁移的账本；nil 时从 context fetch 全部未软删账本
    ///   - backupDirectory: 迁移前备份目录；nil 写 App 私有 AutoBackup 目录，单测可传临时目录验证
    ///   - now: 本次迁移时间戳
    /// - Returns: 本次迁移报告；若本身已全部是 v14 且无残留旧类，第二次执行 `didChange == false`（幂等）。
    static func performMigration(
        context: ModelContext,
        books: [Book]? = nil,
        backupDirectory: URL? = nil,
        now: Date = Date()
    ) throws -> CategoryMigrationReport {
        // 0) 解析目标账本：fetch 失败直接抛错，绝不当空数组继续
        let targetBooks: [Book]
        if let books {
            targetBooks = books.filter { $0.deletedAt == nil }
        } else {
            do {
                targetBooks = try context.fetch(FetchDescriptor<Book>()).filter { $0.deletedAt == nil }
            } catch {
                throw CategoryMigrationError.fetchFailed
            }
        }

        // 1) 动任何模型前必须先做迁移前自动备份；抛错则直接中止（不写任何模型）
        let backupURL = try BackupService.writeMigrationSafetyBackup(
            context: context,
            now: now,
            directory: backupDirectory
        )

        do {
            let allCategoriesBefore = try context.fetch(FetchDescriptor<Category>())
            let allTxns = try context.fetch(FetchDescriptor<Txn>())
            let targetBookIds = Set(targetBooks.map(\.id))
            let originalCategoryIdByTxnId = Dictionary(uniqueKeysWithValues: allTxns.map { ($0.id, $0.categoryId) })
            let initiallyActiveIds = Set(allCategoriesBefore.filter { $0.deletedAt == nil }.map(\.id))

            // 迁移前各账本活跃未归档支出原顺序快照（用于新分类锚点定位与原交通/通讯槽位参考）
            var originalExpenseOrderByBook: [UUID: [Category]] = [:]
            for book in targetBooks {
                originalExpenseOrderByBook[book.id] = activeUnarchivedCategories(
                    in: allCategoriesBefore, bookId: book.id, kind: .expense
                )
            }

            var workingCategories = allCategoriesBefore
            var createdCount = 0
            var createdExpenseByBook: [UUID: [Category]] = [:]

            // ① 先按 seed 补建全部「未软删且未归档」的 v14 目标分类（若只有归档同名类也新建活跃类，绝不复用归档 id）
            for book in targetBooks {
                let created = insertMissingSeedCategories(
                    context: context,
                    bookId: book.id,
                    existingInBook: workingCategories.filter { $0.bookId == book.id }
                )
                workingCategories.append(contentsOf: created)
                createdExpenseByBook[book.id] = created.filter { $0.kind == .expense }
                createdCount += created.count
            }

            // ② 一对多关键词分流 + 退役旧分类软删（只改 categoryId/updatedAt 与旧类 deletedAt）
            for book in targetBooks {
                let bookCategories = workingCategories.filter { $0.bookId == book.id }
                let expenseTargetByName = activeNameMap(in: bookCategories, kind: .expense)
                let incomeTargetByName = activeNameMap(in: bookCategories, kind: .income)
                let fallbackExpense = expenseTargetByName["其他"]
                let fallbackIncome = incomeTargetByName["其他收入"]

                let sources = bookCategories
                    .filter {
                        $0.kind == .expense && $0.deletedAt == nil && !$0.isArchived
                            && (retiredExpenseNames.contains($0.name) || $0.name == "服饰鞋包" || $0.name == "数码")
                    }
                    .sorted(by: categoryOrderLessThan)

                for source in sources {
                    let legacyName = source.name
                    let isRetired = retiredExpenseNames.contains(legacyName)
                    for txn in allTxns where txn.categoryId == source.id {
                        let targetName = targetCategoryName(
                            forLegacyName: legacyName,
                            txnTypeRaw: txn.typeRaw,
                            note: txn.note,
                            payee: txn.payee
                        )
                        if !isRetired, targetName == legacyName, txn.type != .transfer {
                            continue
                        }
                        applyRehang(
                            txn,
                            preferredTarget: expenseTargetByName[targetName],
                            fallbackExpense: fallbackExpense,
                            fallbackIncome: fallbackIncome,
                            now: now
                        )
                    }
                    if isRetired {
                        source.deletedAt = now
                        source.updatedAt = now
                    }
                }
            }

            // ③a 一对一合并（categoryMerges 支出 + incomeMerges 收入）：只挂未软删未归档目标，且校验 kind/type 匹配
            for book in targetBooks {
                let bookCategories = workingCategories.filter { $0.bookId == book.id }
                let expenseTargetByName = activeNameMap(in: bookCategories, kind: .expense)
                let incomeTargetByName = activeNameMap(in: bookCategories, kind: .income)
                let fallbackExpense = expenseTargetByName["其他"]
                let fallbackIncome = incomeTargetByName["其他收入"]

                let sources = bookCategories
                    .filter { $0.deletedAt == nil && !$0.isArchived }
                    .sorted(by: categoryOrderLessThan)

                for source in sources {
                    let newName: String
                    if source.kind == .expense {
                        guard let mapped = SeedData.categoryMerges[source.name] else { continue }
                        newName = mapped
                    } else {
                        guard let mapped = SeedData.incomeMerges[source.name] else { continue }
                        newName = mapped
                    }
                    guard newName != source.name else { continue }
                    let target = source.kind == .expense ? expenseTargetByName[newName] : incomeTargetByName[newName]
                    guard let target else { continue }

                    for txn in allTxns where txn.categoryId == source.id {
                        applyRehang(
                            txn,
                            preferredTarget: target,
                            fallbackExpense: fallbackExpense,
                            fallbackIncome: fallbackIncome,
                            now: now
                        )
                    }
                    source.deletedAt = now
                    source.updatedAt = now
                }
            }

            // ③b 颜色/图标补齐（不中途保存，且不再跑旧 mergeLegacyCategories——上面 ③a 已按严格归档/kind 规则处理）
            for book in targetBooks {
                _ = try SeedData.topUpCategories(
                    context: context,
                    bookId: book.id,
                    saveImmediately: false,
                    mergeLegacy: false
                )
            }

            // ④ 去重只在「未软删且未归档」的同类同名活跃类内部合并；绝不把活跃未归档类并入归档类或软删活跃类
            var mergedDupCount = 0
            for bookId in targetBookIds {
                let activeInBook = workingCategories.filter {
                    $0.bookId == bookId && $0.deletedAt == nil && !$0.isArchived
                }
                var groups: [String: [Category]] = [:]
                for category in activeInBook {
                    groups["\(category.kindRaw)|\(category.name)", default: []].append(category)
                }
                for group in groups.values where group.count > 1 {
                    let sortedGroup = group.sorted(by: categoryOrderLessThan)
                    let keeper = sortedGroup[0]
                    let bookCategories = workingCategories.filter { $0.bookId == bookId }
                    let fallbackExpense = activeNameMap(in: bookCategories, kind: .expense)["其他"]
                    let fallbackIncome = activeNameMap(in: bookCategories, kind: .income)["其他收入"]
                    for duplicate in sortedGroup.dropFirst() {
                        for txn in allTxns where txn.categoryId == duplicate.id {
                            applyRehang(
                                txn,
                                preferredTarget: keeper,
                                fallbackExpense: fallbackExpense,
                                fallbackIncome: fallbackIncome,
                                now: now
                            )
                        }
                        duplicate.deletedAt = now
                        duplicate.updatedAt = now
                        mergedDupCount += 1
                    }
                }
            }

            // ④b 兜底自检（覆盖所有 target 账本流水，含软删流水改挂整洁）：
            // - .transfer 流水 categoryId 置 nil；
            // - 活跃非 transfer 流水若指向已软删分类、或分类 kind 与流水方向不符，重挂到活跃未归档同类名或兜底类。
            let bookCategoriesById: [UUID: [Category]] = Dictionary(
                grouping: workingCategories,
                by: { $0.bookId }
            )
            var categoryById: [UUID: Category] = [:]
            for category in workingCategories {
                categoryById[category.id] = category
            }
            for txn in allTxns where targetBookIds.contains(txn.bookId) {
                if txn.type == .transfer {
                    if txn.categoryId != nil {
                        txn.categoryId = nil
                        txn.updatedAt = now
                    }
                    continue
                }
                guard txn.deletedAt == nil else { continue }
                let desiredKind: CategoryKind = txn.type == .income ? .income : .expense
                let needsFix: Bool
                if let cid = txn.categoryId {
                    if let category = categoryById[cid] {
                        needsFix = category.deletedAt != nil || category.kind != desiredKind
                    } else {
                        needsFix = true
                    }
                } else {
                    needsFix = false
                }
                guard needsFix else { continue }

                let bookCats = bookCategoriesById[txn.bookId] ?? []
                var candidate: Category? = nil
                if let cid = txn.categoryId, let category = categoryById[cid] {
                    candidate = firstActiveUnarchived(in: bookCats, kind: desiredKind, name: category.name)
                }
                applyRehang(
                    txn,
                    preferredTarget: candidate,
                    fallbackExpense: firstActiveUnarchived(in: bookCats, kind: .expense, name: "其他"),
                    fallbackIncome: firstActiveUnarchived(in: bookCats, kind: .income, name: "其他收入"),
                    now: now
                )
            }

            // ④c sortOrder 规整：活跃未归档支出按锚点排好并写连续 0..n-1（其他永远最后）；收入消空洞写连续 0..m-1
            for book in targetBooks {
                let bookCategories = workingCategories.filter { $0.bookId == book.id }
                normalizeExpenseSortOrders(
                    in: bookCategories,
                    originalActiveOrder: originalExpenseOrderByBook[book.id] ?? [],
                    newExpenseCategories: createdExpenseByBook[book.id] ?? [],
                    now: now
                )
                let incomeActive = activeUnarchivedCategories(in: bookCategories, bookId: book.id, kind: .income)
                for (index, category) in incomeActive.enumerated() where category.sortOrder != index {
                    category.sortOrder = index
                    category.updatedAt = now
                }
            }

            // ⑤ 原子保存；保存失败 PersistenceGuard 已回滚，这里抛错让外层不写版本号
            guard PersistenceGuard.save(context, "分类 v14 迁移") else {
                throw CategoryMigrationError.saveFailed
            }

            var rehungCount = 0
            for txn in allTxns {
                let previousId: UUID? = originalCategoryIdByTxnId[txn.id] ?? nil
                if previousId != txn.categoryId {
                    rehungCount += 1
                }
            }
            var retiredCount = 0
            for category in workingCategories where initiallyActiveIds.contains(category.id) && category.deletedAt != nil {
                retiredCount += 1
            }

            return CategoryMigrationReport(
                backupURL: backupURL,
                createdCategoryCount: createdCount,
                retiredCategoryCount: retiredCount,
                rehungTxnCount: rehungCount,
                mergedDuplicateCount: mergedDupCount,
                didSave: true
            )
        } catch {
            context.rollback()
            throw error
        }
    }

    // MARK: - 私有辅助（纯内存映射与顺序计算）

    private static func categoryOrderLessThan(_ lhs: Category, _ rhs: Category) -> Bool {
        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private static func activeUnarchivedCategories(
        in categories: [Category],
        bookId: UUID,
        kind: CategoryKind
    ) -> [Category] {
        categories
            .filter { $0.bookId == bookId && $0.kind == kind && $0.deletedAt == nil && !$0.isArchived }
            .sorted(by: categoryOrderLessThan)
    }

    private static func firstActiveUnarchived(
        in categories: [Category],
        kind: CategoryKind,
        name: String
    ) -> Category? {
        categories
            .filter { $0.kind == kind && $0.name == name && $0.deletedAt == nil && !$0.isArchived }
            .sorted(by: categoryOrderLessThan)
            .first
    }

    /// 每个活跃未归档名字映射到确定性 keeper（最低 sortOrder/createdAt/id），与去重 keeper 口径完全一致。
    private static func activeNameMap(in categories: [Category], kind: CategoryKind) -> [String: Category] {
        var result: [String: Category] = [:]
        let sorted = categories
            .filter { $0.kind == kind && $0.deletedAt == nil && !$0.isArchived }
            .sorted(by: categoryOrderLessThan)
        for category in sorted where result[category.name] == nil {
            result[category.name] = category
        }
        return result
    }

    /// 按流水 type 与目标分类 kind 一致性安全重挂：
    /// - .transfer 一律 categoryId = nil；
    /// - 目标必须未软删、未归档、kind 与流水匹配（income→收入，其余→支出），否则用同 kind 兜底类。
    private static func applyRehang(
        _ txn: Txn,
        preferredTarget: Category?,
        fallbackExpense: Category?,
        fallbackIncome: Category?,
        now: Date
    ) {
        if txn.type == .transfer {
            if txn.categoryId != nil {
                txn.categoryId = nil
                txn.updatedAt = now
            }
            return
        }
        let desiredKind: CategoryKind = txn.type == .income ? .income : .expense
        let destination: Category?
        if let preferredTarget,
           preferredTarget.deletedAt == nil,
           !preferredTarget.isArchived,
           preferredTarget.kind == desiredKind {
            destination = preferredTarget
        } else {
            destination = desiredKind == .income ? fallbackIncome : fallbackExpense
        }
        if let destination, txn.categoryId != destination.id {
            txn.categoryId = destination.id
            txn.updatedAt = now
        }
    }

    /// 插入某账本缺失的 v14 种子分类（只看「未软删且未归档」是否已存在；只有归档同名也新建活跃类；不保存）。
    private static func insertMissingSeedCategories(
        context: ModelContext,
        bookId: UUID,
        existingInBook: [Category]
    ) -> [Category] {
        var created: [Category] = []
        let activeExpenseNames = Set(
            existingInBook.filter { $0.kind == .expense && $0.deletedAt == nil && !$0.isArchived }.map(\.name)
        )
        let activeIncomeNames = Set(
            existingInBook.filter { $0.kind == .income && $0.deletedAt == nil && !$0.isArchived }.map(\.name)
        )

        let existingExpenseOrders = existingInBook.filter { $0.kind == .expense }.map(\.sortOrder)
        var expenseOrder = (existingExpenseOrders.max() ?? -1) + 1
        for seed in SeedData.expenseCategories where !activeExpenseNames.contains(seed.name) {
            let category = Category(
                bookId: bookId,
                name: seed.name,
                kind: .expense,
                iconEmoji: seed.emoji,
                colorHex: seed.colorHex,
                sortOrder: expenseOrder,
                defaultReimbursable: seed.name == "交通出行" || seed.name == "旅行"
            )
            context.insert(category)
            created.append(category)
            expenseOrder += 1
        }

        let existingIncomeOrders = existingInBook.filter { $0.kind == .income }.map(\.sortOrder)
        var incomeOrder = (existingIncomeOrders.max() ?? -1) + 1
        for seed in SeedData.incomeCategories where !activeIncomeNames.contains(seed.name) {
            let category = Category(
                bookId: bookId,
                name: seed.name,
                kind: .income,
                iconEmoji: seed.emoji,
                colorHex: seed.colorHex,
                sortOrder: incomeOrder
            )
            context.insert(category)
            created.append(category)
            incomeOrder += 1
        }
        return created
    }

    /// 活跃未归档支出 sortOrder 重排为连续 0..n-1：
    /// 骨架保留存续旧分类的原始相对顺序，新插入 v14 分类按锚点插入，「其他」永远最后一位。
    private static func normalizeExpenseSortOrders(
        in bookCategories: [Category],
        originalActiveOrder: [Category],
        newExpenseCategories: [Category],
        now: Date
    ) {
        let finalActive = bookCategories.filter { $0.kind == .expense && $0.deletedAt == nil && !$0.isArchived }
        let finalIds = Set(finalActive.map(\.id))
        let newIds = Set(newExpenseCategories.map(\.id))
        let seedIndexByName = Dictionary(
            SeedData.expenseCategories.enumerated().map { ($0.element.name, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )

        // 1) 骨架 = 迁移前活跃未归档中仍存续未归档的分类（保持原相对顺序）
        var ordered: [Category] = []
        var placedIds = Set<UUID>()
        for item in originalActiveOrder where finalIds.contains(item.id) && !placedIds.contains(item.id) {
            ordered.append(item)
            placedIds.insert(item.id)
        }
        // 防御性兜底：若有既非骨架又非本次新建的存续项，先按当前 sortOrder 追加进骨架
        for item in finalActive.sorted(by: categoryOrderLessThan)
        where !placedIds.contains(item.id) && !newIds.contains(item.id) {
            ordered.append(item)
            placedIds.insert(item.id)
        }

        // 2) 新分类锚点插入计划：先放原槽位组（交通、通讯），再放紧跟锚点组，保证组内相邻且互不挤开
        let insertionPlan: [(name: String, afterName: String?, legacySlotName: String?)] = [
            ("交通出行", nil, "交通"),
            ("养车用车", "交通出行", "交通"),
            ("话费", nil, "通讯"),
            ("宽带网络", "话费", "通讯"),
            ("烟酒", "餐饮", nil),
            ("美妆护肤", "服饰鞋包", nil),
            ("家用电器", "数码", nil)
        ]

        func insertBeforeOtherOrAppend(_ item: Category) {
            if let otherIndex = ordered.firstIndex(where: { $0.name == "其他" }) {
                ordered.insert(item, at: otherIndex)
            } else {
                ordered.append(item)
            }
        }

        func insertAfterPredecessorInLegacySlot(_ item: Category, legacyName: String) {
            if let legacyIndex = originalActiveOrder.firstIndex(where: { $0.name == legacyName }) {
                if legacyIndex > 0 {
                    for back in stride(from: legacyIndex - 1, through: 0, by: -1) {
                        let candidateId = originalActiveOrder[back].id
                        if let pos = ordered.firstIndex(where: { $0.id == candidateId }) {
                            ordered.insert(item, at: pos + 1)
                            return
                        }
                    }
                }
                ordered.insert(item, at: 0)
                return
            }
            // 原账本本来就没有这个旧槽位类：落到「其他」之前的兜底位置
            insertBeforeOtherOrAppend(item)
        }

        for spec in insertionPlan {
            guard let item = newExpenseCategories.first(where: { $0.name == spec.name }),
                  finalIds.contains(item.id),
                  !placedIds.contains(item.id) else { continue }

            if let afterName = spec.afterName,
               let anchorPos = ordered.firstIndex(where: { $0.name == afterName }) {
                ordered.insert(item, at: anchorPos + 1)
            } else if let legacySlotName = spec.legacySlotName {
                insertAfterPredecessorInLegacySlot(item, legacyName: legacySlotName)
            } else {
                insertBeforeOtherOrAppend(item)
            }
            placedIds.insert(item.id)
        }

        // 3) 仍未放入的新分类（防御性）放到「其他」前
        for item in newExpenseCategories
            .sorted(by: { (seedIndexByName[$0.name] ?? 999) < (seedIndexByName[$1.name] ?? 999) })
        where finalIds.contains(item.id) && !placedIds.contains(item.id) {
            insertBeforeOtherOrAppend(item)
            placedIds.insert(item.id)
        }

        // 4) 「其他」永远移到最后一位
        if let otherIndex = ordered.firstIndex(where: { $0.name == "其他" }) {
            let other = ordered.remove(at: otherIndex)
            ordered.append(other)
        }

        // 5) 重写连续 sortOrder
        for (index, category) in ordered.enumerated() where category.sortOrder != index {
            category.sortOrder = index
            category.updatedAt = now
        }
    }
}
