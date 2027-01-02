import SwiftUI
import SwiftData

// MARK: - 预览行模型（纯值类型，方便单测与 UI 共用）

struct ImportPreviewItem: Identifiable {
    var id: UUID
    var row: ImportService.ExternalBillRow
    var predictedCategoryId: UUID?
    var predictedCategoryName: String
    var isFallbackOther: Bool
    var isHardDuplicate: Bool
    var isSoftDuplicate: Bool
    var isSkipped: Bool
    var isTransferLike: Bool
    var suggestedKind: CategoryKind?
    /// 用户是否手改过分类（只有手改过才以 categoryIdOverride 写库并锁定）。
    var didEditCategory: Bool
    /// 预览页手改或批量指定的账户 id。
    var accountIdOverride: UUID?

    init(
        id: UUID = UUID(),
        row: ImportService.ExternalBillRow,
        predictedCategoryId: UUID?,
        predictedCategoryName: String,
        isFallbackOther: Bool,
        isHardDuplicate: Bool,
        isSoftDuplicate: Bool,
        isSkipped: Bool,
        isTransferLike: Bool,
        suggestedKind: CategoryKind?,
        didEditCategory: Bool = false,
        accountIdOverride: UUID? = nil
    ) {
        self.id = id
        self.row = row
        self.predictedCategoryId = predictedCategoryId
        self.predictedCategoryName = predictedCategoryName
        self.isFallbackOther = isFallbackOther
        self.isHardDuplicate = isHardDuplicate
        self.isSoftDuplicate = isSoftDuplicate
        self.isSkipped = isSkipped
        self.isTransferLike = isTransferLike
        self.suggestedKind = suggestedKind
        self.didEditCategory = didEditCategory
        self.accountIdOverride = accountIdOverride
    }

    func toExternalBillRow() -> ImportService.ExternalBillRow {
        toExternalBillRow(categoryOverride: didEditCategory ? (predictedCategoryId ?? row.categoryIdOverride) : row.categoryIdOverride)
    }

    func toExternalBillRow(categoryOverride: UUID?) -> ImportService.ExternalBillRow {
        ImportService.ExternalBillRow(
            occurredAt: row.occurredAt,
            externalId: row.externalId,
            amountMinor: Money.absMinor(row.amountMinor),
            kind: row.kind,
            categoryHint: row.categoryHint,
            payee: row.payee,
            note: row.note,
            accountRaw: row.accountRaw,
            isBankTransfer: row.isBankTransfer,
            bankTransferIncoming: row.bankTransferIncoming,
            isTransferLike: row.isTransferLike,
            transferCounterpartyHint: row.transferCounterpartyHint,
            categoryIdOverride: categoryOverride,
            accountIdOverride: accountIdOverride ?? row.accountIdOverride,
            isReimbursable: row.isReimbursable,
            sourceCategoryDetail: row.sourceCategoryDetail
        )
    }

    /// 纯函数：构建预览行（规则中枢预测分类 + 硬重复/软提示标记），不触碰数据库。
    static func buildItems(
        from rows: [ImportService.ExternalBillRow],
        skippedNeutral: Int,
        source: String,
        accounts: [Account],
        categories: [Category],
        existingTxns: [Txn],
        ruleEntries: [RuleHubEntry],
        bookId: UUID,
        defaultAccountId: UUID,
        matchByCardTail: Bool
    ) -> (items: [ImportPreviewItem], skippedNeutralCount: Int) {
        // 非互转中性行不进预览列表（计数已在 skippedNeutral 里），互转行保留供「记为转账 / 不导入」切换。
        let candidateRows = rows.filter { $0.kind != nil || $0.treatsAsTransferLike }
        let marks = ImportDuplicateDetector.analyze(rows: candidateRows, existingTxns: existingTxns)
        let activeCategories = categories.filter { $0.bookId == bookId && $0.deletedAt == nil && !$0.isArchived }

        var items: [ImportPreviewItem] = []
        items.reserveCapacity(candidateRows.count)

        for (index, row) in candidateRows.enumerated() {
            let mark = index < marks.count ? marks[index] : nil
            let isHard = mark?.isHardDuplicate ?? false
            let isSoft = mark?.isSoftSuggestion ?? false
            let isTransfer = row.treatsAsTransferLike
            let kindForClassify: CategoryKind = row.kind ?? (row.bankTransferIncoming ? .income : .expense)

            var predictedId: UUID?
            var predictedName: String
            var fallbackOther = false

            if let overrideId = row.categoryIdOverride,
               let overrideCat = activeCategories.first(where: { $0.id == overrideId }) {
                predictedId = overrideCat.id
                predictedName = overrideCat.name
                fallbackOther = overrideCat.name == "其他" || overrideCat.name == "其他收入"
            } else {
                let detail = [row.sourceCategoryDetail, row.note]
                    .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                let match = RuleEngineHub.classify(
                    kind: kindForClassify,
                    payee: row.payee,
                    text: detail,
                    sourceCategoryName: row.categoryHint,
                    categories: activeCategories,
                    rules: ruleEntries,
                    bookId: bookId
                )
                predictedId = match.categoryId
                predictedName = match.categoryName
                fallbackOther = match.isFallbackOther
            }

            // 未开启尾号识别时所有行统一用默认账户；开启时交 ImportService 按尾号/卡名解析与建卡。
            let accountOverride: UUID? = matchByCardTail ? row.accountIdOverride : defaultAccountId
            // source 仅作来源标识保留入参（统计口径不依赖展示名）
            _ = source
            _ = accounts

            items.append(ImportPreviewItem(
                row: row,
                predictedCategoryId: predictedId,
                predictedCategoryName: predictedName,
                isFallbackOther: fallbackOther,
                isHardDuplicate: isHard,
                isSoftDuplicate: isSoft,
                isSkipped: isSkippedDefault(isHard: isHard),
                isTransferLike: isTransfer,
                suggestedKind: row.kind,
                didEditCategory: false,
                accountIdOverride: accountOverride
            ))
        }

        return (items, skippedNeutral)
    }

    private static func isSkippedDefault(isHard: Bool) -> Bool { isHard }
}

// MARK: - 第 2 步：解析预览页

struct ImportPreviewStepView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var allCategories: [Category]
    @Query private var allAccounts: [Account]
    @Query private var allTxns: [Txn]
    @Query private var books: [Book]

    private let inputSourceName: String
    private let skippedNeutralBase: Int
    private let initialDefaultAccountId: UUID?
    private let bookIdOverride: UUID?
    private let matchByCardTail: Bool
    private let parseNotice: String?
    private let previewSeed: ImportPreviewSeed?
    private let isPreviewRendering: Bool
    private let onImportCompleted: ((Int) -> Void)?

    /// 兜底展示分类（仅用于首帧与预览种子模式展示，不写库）。
    private let fallbackCategories: [Category]
    private let fallbackBookId: UUID

    @State private var items: [ImportPreviewItem]
    @State private var skippedNeutralCount: Int
    @State private var importTransfers: Bool = true
    @State private var selectedDefaultAccountId: UUID?
    @State private var isSelecting: Bool
    @State private var selectedIds: Set<UUID>
    @State private var collapsedDays: Set<Date> = []
    @State private var filter: PreviewFilter = .all
    @State private var didHydrateFromStore = false

    @State private var categorySheetRequest: CategorySheetRequest?
    @State private var editingItem: ImportPreviewItem?
    @State private var showAccountSheet = false
    @State private var showResultAlert = false
    @State private var showErrorAlert = false
    @State private var errorText = ""
    @State private var resultText = ""
    @State private var lastRecordedBatch: ImportBatch?
    @State private var lastImportedCount = 0
    @State private var lastHardDupFiltered = 0
    @State private var isImporting = false

    private enum PreviewFilter: String, CaseIterable {
        case all
        case fallbackOther
        case softDuplicate
        case transfer

        var title: String {
            switch self {
            case .all: return "全部"
            case .fallbackOther: return "仅看待核对"
            case .softDuplicate: return "仅看疑似重复"
            case .transfer: return "仅看互转"
            }
        }
    }

    private struct PreviewDayGroup: Identifiable {
        let day: Date
        let items: [ImportPreviewItem]
        var id: Date { day }
    }

    /// 分类弹窗请求：自带唯一 token，配合 `.sheet(item:)` 每次弹出全新实例，彻底杜绝复用上次勾选状态。
    private struct CategorySheetRequest: Identifiable {
        let id = UUID()
        let targetIds: [UUID]
        let kind: CategoryKind
        let categoryId: UUID?
    }

    init(
        rows: [ImportService.ExternalBillRow] = [],
        sourceName: String = "",
        skippedNeutral: Int = 0,
        defaultAccountId: UUID? = nil,
        bookId: UUID? = nil,
        matchByCardTail: Bool = true,
        parseNotice: String? = nil,
        previewSeed: ImportPreviewSeed? = nil,
        isPreviewRendering: Bool = false,
        initialSelectionMode: Bool = false,
        onImportCompleted: ((Int) -> Void)? = nil
    ) {
        let seed = previewSeed
        let effectiveRows = seed?.rows ?? rows
        let effectiveSource = seed?.sourceName ?? sourceName
        let effectiveBookId = bookId ?? BookScope.currentId ?? UUID()

        var cats: [Category] = []
        for (idx, s) in SeedData.expenseCategories.enumerated() {
            cats.append(Category(
                bookId: effectiveBookId, name: s.name, kind: .expense,
                iconEmoji: s.emoji, colorHex: s.colorHex, sortOrder: idx
            ))
        }
        for (idx, s) in SeedData.incomeCategories.enumerated() {
            cats.append(Category(
                bookId: effectiveBookId, name: s.name, kind: .income,
                iconEmoji: s.emoji, colorHex: s.colorHex, sortOrder: 100 + idx
            ))
        }
        let fallbackDefault = defaultAccountId ?? UUID()
        let built = ImportPreviewItem.buildItems(
            from: effectiveRows,
            skippedNeutral: skippedNeutral,
            source: effectiveSource,
            accounts: [],
            categories: cats,
            existingTxns: [],
            ruleEntries: [],
            bookId: effectiveBookId,
            defaultAccountId: fallbackDefault,
            matchByCardTail: matchByCardTail
        )

        let startSelecting = initialSelectionMode || (seed?.previewSelectionMode ?? false)
        var initialSelected = Set<UUID>()
        if startSelecting {
            for item in built.items where !item.isHardDuplicate {
                if initialSelected.count < 2 { initialSelected.insert(item.id) }
            }
        }

        self.inputSourceName = effectiveSource
        self.skippedNeutralBase = skippedNeutral
        self.initialDefaultAccountId = defaultAccountId
        self.bookIdOverride = bookId
        self.matchByCardTail = matchByCardTail
        self.parseNotice = parseNotice
        self.previewSeed = seed
        self.isPreviewRendering = isPreviewRendering
        self.onImportCompleted = onImportCompleted
        self.fallbackCategories = cats
        self.fallbackBookId = effectiveBookId
        _items = State(initialValue: built.items)
        _skippedNeutralCount = State(initialValue: built.skippedNeutralCount)
        _isSelecting = State(initialValue: startSelecting)
        _selectedIds = State(initialValue: initialSelected)
        _selectedDefaultAccountId = State(initialValue: defaultAccountId)
    }

    // MARK: - 派生数据

    private var activeStoreCategories: [Category] {
        allCategories.filter { $0.bookId == effectiveBookId && $0.deletedAt == nil && !$0.isArchived }
    }

    private var displayCategories: [Category] {
        activeStoreCategories.isEmpty ? fallbackCategories : activeStoreCategories
    }

    private var activeBookAccounts: [Account] {
        allAccounts.filter { $0.bookId == effectiveBookId && $0.deletedAt == nil && !$0.isArchived && !$0.isSystem }
    }

    private var effectiveBookId: UUID {
        if let bookIdOverride { return bookIdOverride }
        if let bookScope = BookScope.currentId { return bookScope }
        if let first = books.first(where: { $0.deletedAt == nil && !$0.isArchived })?.id { return first }
        return fallbackBookId
    }

    private func categoryForItem(_ item: ImportPreviewItem) -> Category? {
        resolvedStoreCategory(for: item)
    }

    /// 统一解析该行对应的真实 store 分类：行图标、行标题文字与修改分类弹窗预选共用同一结果，绝不各说各话。
    private func resolvedStoreCategory(for item: ImportPreviewItem) -> Category? {
        let pool = activeStoreCategories.isEmpty ? fallbackCategories : activeStoreCategories
        if let cid = item.predictedCategoryId, let hit = pool.first(where: { $0.id == cid }) {
            return hit
        }
        let expectedKind = item.row.kind ?? item.suggestedKind
        return pool.first { $0.name == item.predictedCategoryName && (expectedKind == nil || $0.kind == expectedKind) }
            ?? pool.first { $0.name == item.predictedCategoryName }
    }

    private func displayCategoryName(for item: ImportPreviewItem) -> String {
        categoryForItem(item)?.name ?? item.predictedCategoryName
    }

    private var filteredItems: [ImportPreviewItem] {
        switch filter {
        case .all: return items
        case .fallbackOther: return items.filter { $0.isFallbackOther && !$0.isHardDuplicate && !$0.isTransferLike }
        case .softDuplicate:
            // 成对显示：不仅显示被标软重复的行，也把它同批里「同日同额同方向」的首笔伙伴一起带出来（原逻辑只标后一笔导致孤零零一行）
            let flaggedKeys = Set(items.filter { $0.isSoftDuplicate && !$0.isHardDuplicate && $0.row.kind != nil }.map { dayAmountSignature($0) })
            return items.filter { !$0.isHardDuplicate && $0.row.kind != nil && flaggedKeys.contains(dayAmountSignature($0)) }
        case .transfer: return items.filter { $0.isTransferLike }
        }
    }

    private var dayGroups: [PreviewDayGroup] {
        var order: [Date] = []
        var buckets: [Date: [ImportPreviewItem]] = [:]
        for item in filteredItems {
            let day = AppCalendar.gregorian.startOfDay(for: item.row.occurredAt)
            if buckets[day] == nil { order.append(day) }
            buckets[day, default: []].append(item)
        }
        // 日期分组按日期降序排列（最新日期在上，与 iCost 一致），仅排序 UI 分组不改原始 items 顺序
        return order.sorted(by: { $0 > $1 }).map { day in
            var bucket = buckets[day] ?? []
            if filter == .softDuplicate {
                // 同一疑似组内按配对 key 聚簇，同 key 的首笔在前、疑似重复行紧挨其后，成对相邻展示
                bucket.sort { lhs, rhs in
                    let ka = dayAmountSignature(lhs)
                    let kb = dayAmountSignature(rhs)
                    if ka != kb { return ka < kb }
                    if lhs.isSoftDuplicate != rhs.isSoftDuplicate { return !lhs.isSoftDuplicate }
                    return lhs.row.occurredAt < rhs.row.occurredAt
                }
            }
            return PreviewDayGroup(day: day, items: bucket)
        }
    }

    private func isEffectivelySkipped(_ item: ImportPreviewItem) -> Bool {
        item.isSkipped || item.isHardDuplicate || (item.isTransferLike && !importTransfers)
    }

    private var willImportItems: [ImportPreviewItem] {
        items.filter { !isEffectivelySkipped($0) }
    }

    private var hardDuplicateCount: Int {
        items.filter(\.isHardDuplicate).count
    }

    private var softDuplicateCount: Int {
        items.filter(\.isSoftDuplicate).count
    }

    private var fallbackOtherCount: Int {
        items.filter { $0.isFallbackOther && !$0.isHardDuplicate && !$0.isTransferLike && $0.row.kind != nil }.count
    }

    private var transferLikeCount: Int {
        items.filter { $0.isTransferLike && !$0.isHardDuplicate }.count
    }

    private var expenseCountToImport: Int {
        willImportItems.filter { $0.row.kind == .expense && !$0.isTransferLike }.count
    }

    private var incomeCountToImport: Int {
        willImportItems.filter { $0.row.kind == .income && !$0.isTransferLike }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("解析预览", mode: .push) {
                Button("确定导入") { confirmImport() }
                    .buttonStyle(.plain)
                    .ledgerHeaderCapsule(enabled: !willImportItems.isEmpty && !isImporting)
                    .disabled(willImportItems.isEmpty || isImporting)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                    overviewSection

                    if let parseNotice, !parseNotice.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.circle")
                                .foregroundStyle(Theme.warning)
                            Text(parseNotice)
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .padding(Theme.Spacing.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .cardStyle()
                    }

                    if transferLikeCount > 0 {
                        transferSwitchCard
                    }

                    Text("点分类改分类 · 点条目编辑明细")
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, Theme.Spacing.xs)

                    listHeader
                    billGroupsList
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.top, Theme.Spacing.s)
                .padding(.bottom, Theme.Spacing.xxl)
            }
            .background(Theme.pageBackground)
            .contentMargins(.bottom, isSelecting ? 150 : 24, for: .scrollContent)
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                batchToolbar
            }
        }
        .sheet(item: $categorySheetRequest) { request in
            ImportPreviewCategorySheet(
                initialKind: request.kind,
                initialCategoryId: request.categoryId,
                categories: activeStoreCategories.isEmpty ? fallbackCategories : activeStoreCategories
            ) { pickedCategoryId, rememberRule in
                applyCategoryChange(categoryId: pickedCategoryId, rememberRule: rememberRule, targetIds: request.targetIds)
            }
            .id(request.id)
        }
        .sheet(item: $editingItem) { target in
            ImportItemEditSheet(
                item: target,
                accounts: activeBookAccounts,
                categories: activeStoreCategories.isEmpty ? fallbackCategories : activeStoreCategories
            ) { result in
                applyItemEdit(itemId: target.id, result: result)
            }
        }
        .sheet(isPresented: $showAccountSheet) {
            let pool = activeBookAccounts
            ImportAccountPickerSheet(
                title: "批量修改账户",
                accounts: pool,
                selectedId: nil
            ) { accountId in
                applyAccountChange(accountId: accountId)
            }
        }
        .alert("导入完成", isPresented: $showResultAlert) {
            if lastBatchCanUndo {
                Button("撤销本次导入", role: .destructive) { undoLastImport() }
            }
            Button("完成") { dismiss() }
        } message: {
            Text(resultText)
        }
        .alert("未能导入", isPresented: $showErrorAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorText)
        }
        .onAppear {
            if !isPreviewRendering, previewSeed == nil, !didHydrateFromStore {
                hydrateFromStoreOnce()
            } else if previewSeed != nil, !didHydrateFromStore {
                hydrateFromStoreOnce()
            }
        }
    }

    // MARK: - 顶下各区块

    private var overviewSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("概览")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.primary)
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                Text("支出 \(expenseCountToImport) 条 · 收入 \(incomeCountToImport) 条")
                    .font(Theme.Fonts.rowTitleStrong)
                    .foregroundStyle(.primary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Theme.Spacing.s) {
                        if hardDuplicateCount > 0 {
                            statPill("订单号重复跳过 \(hardDuplicateCount)", tint: Theme.textSecondary, bg: Theme.subtleBackground)
                        }
                        if softDuplicateCount > 0 {
                            Button {
                                filter = filter == .softDuplicate ? .all : .softDuplicate
                            } label: {
                                statPill("同日同额疑似 \(softDuplicateCount)", tint: Theme.warning, bg: Theme.warning.opacity(0.12))
                            }
                            .buttonStyle(.plain)
                        }
                        if fallbackOtherCount > 0 {
                            Button {
                                filter = filter == .fallbackOther ? .all : .fallbackOther
                            } label: {
                                statPill("落「其他」待核对 \(fallbackOtherCount)", tint: Theme.warning, bg: Theme.warning.opacity(0.12))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if skippedNeutralCount > 0 || (transferLikeCount > 0 && !importTransfers) {
                    Text("\(skippedNeutralCount + (importTransfers ? 0 : transferLikeCount)) 条不计收支项未计入")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(Theme.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
        }
    }

    private func statPill(_ text: String, tint: Color, bg: Color) -> some View {
        Text(text)
            .font(Theme.Fonts.smallStrong)
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(bg, in: Capsule())
    }

    private var transferSwitchCard: some View {
        HStack(spacing: Theme.Spacing.m) {
            Text("提现/互转 \(transferLikeCount) 笔")
                .font(Theme.Fonts.rowTitleStrong)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            LedgerSegmentedControl(
                options: [
                    LedgerSegmentedOption(value: true, title: "记为转账"),
                    LedgerSegmentedOption(value: false, title: "不导入")
                ],
                selection: $importTransfers
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(padding: 0)
    }

    private var listHeader: some View {
        HStack {
            Text("账单列表")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.primary)
            Spacer(minLength: Theme.Spacing.s)
            if isSelecting {
                Button(selectedIds.count == selectableFilteredIds.count && !selectedIds.isEmpty ? "取消全选" : "全选") {
                    toggleSelectAllFiltered()
                }
                .font(Theme.Fonts.footnoteStrong)
                .foregroundStyle(Theme.accent)
                .frame(minHeight: 44)
            } else {
                Menu {
                    ForEach(PreviewFilter.allCases, id: \.self) { option in
                        Button {
                            filter = option
                        } label: {
                            if filter == option {
                                Label(option.title, systemImage: "checkmark")
                            } else {
                                Text(option.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(filter == .all ? "筛选" : filter.title)
                            .font(Theme.Fonts.footnoteStrong)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
                }

                Button("批量") { enterSelection(with: nil) }
                    .font(Theme.Fonts.footnoteStrong)
                    .foregroundStyle(Theme.accent)
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
    }

    private var billGroupsList: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            if filteredItems.isEmpty {
                Text("当前筛选条件下没有账单")
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(Theme.Spacing.xl)
                    .frame(maxWidth: .infinity)
                    .cardStyle()
            }
            if filter == .softDuplicate {
                Text("「已在账本 / 配对首笔」为已有记录；「疑似重复」为本次新行，确认重复点减号跳过。")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(Theme.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .cardStyle(padding: 0)
            }
            ForEach(dayGroups) { group in
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    HStack(spacing: Theme.Spacing.s) {
                        Text(dayTitle(group.day))
                            .font(Theme.Fonts.smallStrong)
                            .foregroundStyle(Theme.textSecondary)
                        Spacer(minLength: Theme.Spacing.s)
                        if filter == .softDuplicate {
                            Text("\(group.items.filter { $0.isSoftDuplicate }.count) 笔疑似待确认")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                        } else {
                            Text("支出 \(Money.format(dayExpenseMinor(group.items)))")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                                .monospacedDigit()
                        }
                        Button {
                            if collapsedDays.contains(group.day) {
                                collapsedDays.remove(group.day)
                            } else {
                                collapsedDays.insert(group.day)
                            }
                        } label: {
                            Image(systemName: collapsedDays.contains(group.day) ? "chevron.down" : "chevron.up")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.textTertiary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(collapsedDays.contains(group.day) ? "展开当天" : "折叠当天")
                    }

                    if !collapsedDays.contains(group.day) {
                        VStack(spacing: 0) {
                            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                                if filter == .softDuplicate {
                                    let isHeadOfPair = index == 0 || dayAmountSignature(group.items[index - 1]) != dayAmountSignature(item)
                                    if isHeadOfPair {
                                        ForEach(libraryMatches(for: item), id: \.id) { libTxn in
                                            libraryReferenceRow(libTxn)
                                            LedgerHairline(leading: isSelecting ? 88 : 60, trailing: Theme.Spacing.l)
                                        }
                                    }
                                }
                                previewRow(item)
                                if index < group.items.count - 1 {
                                    LedgerHairline(leading: isSelecting ? 88 : 60, trailing: Theme.Spacing.l)
                                }
                            }
                        }
                        .cardStyle(padding: 0)
                    }
                }
            }
        }
    }

    private func dayTitle(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: date)
    }

    private func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private func dayExpenseMinor(_ dayItems: [ImportPreviewItem]) -> Int64 {
        var total: Int64 = 0
        for item in dayItems where !isEffectivelySkipped(item) && item.row.kind == .expense {
            total += Money.absMinor(item.row.amountMinor)
        }
        return total
    }

    private var selectableFilteredIds: [UUID] {
        // 「仅看疑似重复」下的全选只选中真正被标疑似的行，绝不把只是带出来对照的「配对首笔」一起选中误跳过
        filteredItems.filter { !$0.isHardDuplicate && (filter != .softDuplicate || $0.isSoftDuplicate) }.map(\.id)
    }

    private func dayAmountSignature(_ item: ImportPreviewItem) -> String {
        let day = Int(AppCalendar.gregorian.startOfDay(for: item.row.occurredAt).timeIntervalSince1970)
        let dir = item.row.kind == .income ? 1 : 0
        return "\(day)|\(dir)|\(Money.absMinor(item.row.amountMinor))"
    }

    /// 库内已有且与本行同日同额同方向的有效流水（最多取前 3 笔防刷屏），用于对照「账本里已有那笔」。
    private func libraryMatches(for item: ImportPreviewItem) -> [Txn] {
        guard filter == .softDuplicate, let kind = item.row.kind else { return [] }
        let day = AppCalendar.gregorian.startOfDay(for: item.row.occurredAt)
        let amount = Money.absMinor(item.row.amountMinor)
        let matches = allTxns.filter { txn in
            txn.deletedAt == nil && (txn.type == .expense || txn.type == .income)
                && txn.bookId == effectiveBookId
                && ((kind == .income && txn.type == .income) || (kind != .income && txn.type == .expense))
                && AppCalendar.gregorian.startOfDay(for: txn.occurredAt) == day
                && Money.absMinor(txn.amountMinor) == amount
        }
        return Array(matches.sorted { $0.occurredAt < $1.occurredAt }.prefix(3))
    }

    private func libraryReferenceRow(_ txn: Txn) -> some View {
        let cat = txn.categoryId.flatMap { id in displayCategories.first { $0.id == id } }
        let accName = allAccounts.first { $0.id == txn.accountId }?.name ?? "已有账户"
        let detailParts = [timeString(txn.occurredAt), txn.note, txn.payee, accName]
            .compactMap { value -> String? in
                guard let s = value, !s.isEmpty else { return nil }
                return s
            }
            .joined(separator: " · ")
        return HStack(spacing: 10) {
            CategoryIconView(category: cat, size: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(cat?.name ?? (txn.type == .income ? "收入" : "支出"))
                    .font(Theme.Fonts.rowTitleStrong)
                    .foregroundStyle(.primary)
                HStack(spacing: 5) {
                    Text(detailParts)
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    tinyBadge("已在账本", color: Theme.textSecondary)
                }
            }
            Spacer(minLength: 4)
            Text(Money.format(Money.absMinor(txn.amountMinor)))
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.subtleBackground)
    }

    // MARK: - 单行

    private func previewRow(_ item: ImportPreviewItem) -> some View {
        HStack(spacing: 10) {
            if isSelecting {
                Image(systemName: selectedIds.contains(item.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 21))
                    .foregroundStyle(selectedIds.contains(item.id) && !item.isHardDuplicate ? Theme.accent : Theme.textTertiary)
                    .frame(width: 26, alignment: .center)
            }

            CategoryIconView(category: categoryForItem(item), size: 36)

            VStack(alignment: .leading, spacing: 4) {
                Button {
                    if isSelecting {
                        toggleSelection(item)
                    } else if !item.isHardDuplicate {
                        categorySheetRequest = makeCategorySheetRequest(for: [item.id])
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(item.isTransferLike && importTransfers ? "互转 · \(displayCategoryName(for: item))" : displayCategoryName(for: item))
                            .font(Theme.Fonts.rowTitleStrong)
                            .foregroundStyle(isEffectivelySkipped(item) ? Theme.textSecondary : .primary)
                            .lineLimit(1)
                        if !item.isTransferLike {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                HStack(spacing: 5) {
                    Text(subtitleLine(item))
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    if item.isHardDuplicate {
                        tinyBadge("已导入", color: Theme.warning)
                    } else if item.isSoftDuplicate {
                        tinyBadge("疑似重复", color: Theme.warning)
                    } else if filter == .softDuplicate {
                        tinyBadge("配对首笔", color: Theme.textSecondary)
                    }
                    if item.isTransferLike {
                        tinyBadge("互转", color: Theme.accent)
                    }
                }
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 4) {
                Text(amountText(item))
                    .font(Theme.Fonts.amountM)
                    .monospacedDigit()
                    .foregroundStyle(amountColor(item))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if !isSelecting {
                    if item.isHardDuplicate {
                        Text("已导入·跳过").font(Theme.Fonts.small).foregroundStyle(Theme.textTertiary)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    } else if item.isTransferLike && !importTransfers {
                        Text("不导入").font(Theme.Fonts.small).foregroundStyle(Theme.textTertiary)
                    } else if item.isSkipped {
                        Button("已跳过·恢复") { toggleSkip(item.id) }
                            .font(Theme.Fonts.smallStrong)
                            .foregroundStyle(Theme.warning)
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .frame(minHeight: 28)
                    } else if filter == .softDuplicate && !item.isSoftDuplicate {
                        Text("保留").font(Theme.Fonts.small).foregroundStyle(Theme.textTertiary)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    } else {
                        // 正常待导入行只放低调的减号小图标钮供单行跳过，避免每行都印「跳过」二字造成全跳过的错觉
                        Button { toggleSkip(item.id) } label: {
                            Image(systemName: "minus.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.textTertiary)
                                .frame(width: 32, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("跳过这条")
                    }
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .contentShape(Rectangle())
        .opacity(isEffectivelySkipped(item) ? 0.55 : 1)
        .onTapGesture {
            if isSelecting {
                toggleSelection(item)
            } else if !item.isHardDuplicate {
                editingItem = item
            }
        }
        .onLongPressGesture(minimumDuration: 0.35) {
            enterSelection(with: item.id)
        }
        .accessibilityElement(children: .contain)
    }

    private func subtitleLine(_ item: ImportPreviewItem) -> String {
        let cleanNote = SeedData.strippingSubcategoryTag(item.row.note) ?? ""
        let fallback = cleanNote.isEmpty ? (item.row.payee ?? item.row.categoryHint) : cleanNote
        let shortNote = fallback.isEmpty ? "账单明细" : fallback
        if let aid = item.accountIdOverride,
           let account = allAccounts.first(where: { $0.id == aid }) {
            return "\(timeString(item.row.occurredAt)) · \(shortNote) · \(account.name)"
        }
        return "\(timeString(item.row.occurredAt)) · \(shortNote)"
    }

    private func tinyBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(Theme.Fonts.micro)
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.12), in: Capsule())
            .fixedSize()
    }

    private func amountText(_ item: ImportPreviewItem) -> String {
        let magnitude = Money.format(Money.absMinor(item.row.amountMinor))
        if item.isTransferLike {
            return importTransfers ? "转 \(magnitude)" : magnitude
        }
        return item.row.kind == .income ? "+\(magnitude)" : "-\(magnitude)"
    }

    private func amountColor(_ item: ImportPreviewItem) -> Color {
        if item.isTransferLike { return Theme.transfer }
        return item.row.kind == .income ? Theme.income : Color.primary
    }

    // MARK: - 交互动作

    private var batchToolbar: some View {
        VStack(spacing: Theme.Spacing.s) {
            HStack {
                Button("取消") { exitSelection() }
                    .font(Theme.Fonts.footnoteStrong)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(minHeight: 44)
                Spacer()
                Text("已选 \(selectedIds.count) 笔")
                    .font(Theme.Fonts.rowTitleStrong)
                    .foregroundStyle(.primary)
                Spacer()
                Button("完成") { exitSelection() }
                    .font(Theme.Fonts.footnoteStrong)
                    .foregroundStyle(Theme.accent)
                    .frame(minWidth: 44, minHeight: 44)
            }
            HStack(spacing: Theme.Spacing.s) {
                batchActionButton("改分类", systemImage: "tag") {
                    guard !selectedIds.isEmpty else { return }
                    categorySheetRequest = makeCategorySheetRequest(for: Array(selectedIds))
                }
                batchActionButton("改账户", systemImage: "creditcard") {
                    guard !selectedIds.isEmpty else { return }
                    showAccountSheet = true
                }
                batchActionButton("跳过/恢复", systemImage: "arrow.uturn.forward") {
                    toggleSkipForSelection()
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.s)
        .padding(.bottom, Theme.Spacing.s)
        .background(Theme.pageBackground)
        .overlay(alignment: .top) {
            LedgerHairline()
        }
    }

    private func batchActionButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.caption)
                Text(title)
                    .font(Theme.Fonts.footnoteStrong)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(Theme.accent)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(selectedIds.isEmpty)
        .opacity(selectedIds.isEmpty ? 0.5 : 1)
    }

    private func enterSelection(with itemId: UUID?) {
        Haptics.tap()
        isSelecting = true
        if let itemId {
            selectedIds.insert(itemId)
        }
    }

    private func exitSelection() {
        isSelecting = false
        selectedIds = []
    }

    private func toggleSelection(_ item: ImportPreviewItem) {
        guard !item.isHardDuplicate else { return }
        if filter == .softDuplicate, !item.isSoftDuplicate {
            // 对照用的配对首笔不可被勾选跳过，防止误跳原本想保留的账单
            return
        }
        if selectedIds.contains(item.id) {
            selectedIds.remove(item.id)
        } else {
            selectedIds.insert(item.id)
        }
    }

    private func toggleSelectAllFiltered() {
        let ids = selectableFilteredIds
        if selectedIds.isSuperset(of: ids) {
            selectedIds.subtract(ids)
        } else {
            selectedIds.formUnion(ids)
        }
    }

    private func toggleSkip(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }), !items[idx].isHardDuplicate else { return }
        if filter == .softDuplicate, !items[idx].isSoftDuplicate {
            return // 对照用的配对首笔不可被跳过
        }
        items[idx].isSkipped.toggle()
    }

    private func toggleSkipForSelection() {
        let ids = selectedIds
        guard !ids.isEmpty else { return }
        let nonHardTargets = items.filter { ids.contains($0.id) && !$0.isHardDuplicate }
        let allCurrentlySkipped = nonHardTargets.allSatisfy { $0.isSkipped }
        for idx in items.indices where ids.contains(items[idx].id) && !items[idx].isHardDuplicate {
            items[idx].isSkipped = !allCurrentlySkipped
        }
        exitSelection()
    }

    /// 在点击的当下直接算好目标 ids、收支方向与预选分类（预选严格取 store 分类 id，与行上展示的分类一致）。
    private func makeCategorySheetRequest(for ids: [UUID]) -> CategorySheetRequest {
        let targetSet = Set(ids)
        let targets = items.filter { targetSet.contains($0.id) && !$0.isHardDuplicate }
        guard !targets.isEmpty else {
            return CategorySheetRequest(targetIds: ids, kind: .expense, categoryId: nil)
        }
        let nonTransferTargets = targets.filter { !$0.isTransferLike }
        let seedItem = nonTransferTargets.first ?? targets[0]
        let seedCat = resolvedStoreCategory(for: seedItem)
        let kind = seedCat?.kind ?? seedItem.row.kind ?? seedItem.suggestedKind ?? .expense
        var initialId: UUID? = nil
        if !nonTransferTargets.isEmpty {
            let resolvedIds = nonTransferTargets.compactMap { resolvedStoreCategory(for: $0)?.id }
            if resolvedIds.count == nonTransferTargets.count, let firstId = resolvedIds.first,
               resolvedIds.allSatisfy({ $0 == firstId }) {
                initialId = firstId
            }
        }
        return CategorySheetRequest(targetIds: targets.map(\.id), kind: kind, categoryId: initialId)
    }

    private func applyCategoryChange(categoryId: UUID, rememberRule: Bool, targetIds: [UUID]) {
        let pool = activeStoreCategories.isEmpty ? fallbackCategories : activeStoreCategories
        guard let category = pool.first(where: { $0.id == categoryId }) else { return }
        let targetSet = Set(targetIds)
        for idx in items.indices where targetSet.contains(items[idx].id) {
            items[idx].predictedCategoryId = category.id
            items[idx].predictedCategoryName = category.name
            items[idx].isFallbackOther = category.name == "其他" || category.name == "其他收入"
            items[idx].didEditCategory = true
            if !items[idx].isTransferLike, items[idx].row.kind != category.kind {
                let old = items[idx].row
                items[idx].row = ImportService.ExternalBillRow(
                    occurredAt: old.occurredAt,
                    externalId: old.externalId,
                    amountMinor: old.amountMinor,
                    kind: category.kind,
                    categoryHint: category.name,
                    payee: old.payee,
                    note: old.note,
                    accountRaw: old.accountRaw,
                    isBankTransfer: old.isBankTransfer,
                    bankTransferIncoming: old.bankTransferIncoming,
                    isTransferLike: old.isTransferLike,
                    transferCounterpartyHint: old.transferCounterpartyHint,
                    categoryIdOverride: category.id,
                    accountIdOverride: old.accountIdOverride,
                    isReimbursable: old.isReimbursable,
                    sourceCategoryDetail: old.sourceCategoryDetail
                )
            }
        }

        if rememberRule {
            rememberRulesForTargets(category: category, targetSet: targetSet)
        }
        if isSelecting { exitSelection() }
    }

    /// 条目明细编辑保存：同步金额、收支方向、分类、账户、时间、备注与跳过状态；改方向后自动脱离互转口径。
    private func applyItemEdit(itemId: UUID, result: ImportItemEditResult) {
        guard let idx = items.firstIndex(where: { $0.id == itemId }) else { return }
        let old = items[idx].row
        let nextIsTransfer = result.isTransfer
        let nextCategoryId = nextIsTransfer ? nil : result.categoryId
        let resolvedCat: Category? = nextCategoryId.flatMap { cid in
            (activeStoreCategories.isEmpty ? fallbackCategories : activeStoreCategories).first { $0.id == cid }
        }
        let trimmedNote = result.note.trimmingCharacters(in: .whitespacesAndNewlines)

        items[idx].row = ImportService.ExternalBillRow(
            occurredAt: result.occurredAt,
            externalId: old.externalId,
            amountMinor: Money.absMinor(result.amountMinor),
            kind: nextIsTransfer ? nil : result.kind,
            categoryHint: resolvedCat?.name ?? old.categoryHint,
            payee: old.payee,
            note: trimmedNote.isEmpty ? nil : trimmedNote,
            accountRaw: old.accountRaw,
            isBankTransfer: nextIsTransfer ? old.isBankTransfer : false,
            bankTransferIncoming: nextIsTransfer ? old.bankTransferIncoming : false,
            isTransferLike: nextIsTransfer,
            transferCounterpartyHint: nextIsTransfer ? old.transferCounterpartyHint : nil,
            categoryIdOverride: nextCategoryId,
            accountIdOverride: result.accountId,
            isReimbursable: old.isReimbursable,
            sourceCategoryDetail: old.sourceCategoryDetail
        )
        items[idx].isTransferLike = nextIsTransfer
        items[idx].suggestedKind = nextIsTransfer ? nil : result.kind
        items[idx].accountIdOverride = result.accountId
        if !nextIsTransfer, let cat = resolvedCat {
            items[idx].predictedCategoryId = cat.id
            items[idx].predictedCategoryName = cat.name
            items[idx].isFallbackOther = cat.name == "其他" || cat.name == "其他收入"
            items[idx].didEditCategory = true
        } else if nextIsTransfer {
            items[idx].predictedCategoryName = "互转"
        }
        if !items[idx].isHardDuplicate {
            items[idx].isSkipped = result.isSkipped
        }
    }

    private func rememberRulesForTargets(category: Category, targetSet: Set<UUID>) {
        // 只把库内真实存在的分类写成规则，避免预览兜底临时分类 id 落规则表
        let storePool = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        guard storePool.contains(where: { $0.id == category.id }) else { return }
        let bookId = effectiveBookId
        var rememberedKeywords = Set<String>()
        var anyWritten = false
        for item in items where targetSet.contains(item.id) {
            guard let payee = item.row.payee?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !payee.isEmpty,
                  RuleHubStore.canonicalKeyword(payee) != nil else { continue }
            if rememberedKeywords.contains(payee) { continue }
            rememberedKeywords.insert(payee)
            let outcome = try? RuleHubStore.rememberRule(
                context: context,
                keyword: payee,
                categoryId: category.id,
                kind: category.kind,
                bookId: bookId,
                asUserConfirmed: true,
                save: false,
                computeImpact: false
            )
            if outcome?.didWrite == true { anyWritten = true }
        }
        if anyWritten {
            // 整批记住规则只在循环结束后做一次原子保存（失败自动 rollback）
            _ = PersistenceGuard.save(context, "批量记住分类规则")
        }
    }

    private func applyAccountChange(accountId: UUID) {
        let targetSet = Set(selectedIds)
        for idx in items.indices where targetSet.contains(items[idx].id) {
            items[idx].accountIdOverride = accountId
        }
        showAccountSheet = false
        exitSelection()
    }

    /// 从库内刷新一次真实分类/账户/已有流水，使预览分类 id 与去重和落库完全一致。
    private func hydrateFromStoreOnce() {
        didHydrateFromStore = true
        let cats = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let accs = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let txns = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        let realCats = cats.filter { $0.bookId == effectiveBookId && $0.deletedAt == nil && !$0.isArchived }
        guard !realCats.isEmpty else {
            if selectedDefaultAccountId == nil {
                selectedDefaultAccountId = accs.first { $0.bookId == effectiveBookId && $0.deletedAt == nil && !$0.isSystem }?.id
            }
            return
        }
        let realAccs = accs.filter { $0.bookId == effectiveBookId && $0.deletedAt == nil && !$0.isArchived && !$0.isSystem }
        if selectedDefaultAccountId == nil {
            selectedDefaultAccountId = initialDefaultAccountId ?? realAccs.first?.id
        }
        let rules = RuleHubStore.loadEntries(context: context, bookId: effectiveBookId)
        let rebuilt = ImportPreviewItem.buildItems(
            from: (previewSeed?.rows ?? items.map(\.row)),
            skippedNeutral: skippedNeutralBase,
            source: inputSourceName,
            accounts: realAccs,
            categories: realCats,
            existingTxns: txns,
            ruleEntries: rules,
            bookId: effectiveBookId,
            defaultAccountId: selectedDefaultAccountId ?? UUID(),
            matchByCardTail: matchByCardTail
        ).items

        items = rebuilt.enumerated().map { index, newItem -> ImportPreviewItem in
            var copy = newItem
            // 顺序一致时保留用户已做选择（若期间未操作，oldById 空不生效）
            if index < items.count {
                let old = items[index]
                copy.id = old.id // 保留 id，使多选 selectedIds 在水合后依然准确命中行
                if old.didEditCategory {
                    copy.predictedCategoryId = old.predictedCategoryId
                    copy.predictedCategoryName = old.predictedCategoryName
                    copy.isFallbackOther = old.isFallbackOther
                    copy.didEditCategory = true
                }
                copy.isSkipped = old.isSkipped
                copy.accountIdOverride = old.accountIdOverride
            }
            return copy
        }
    }

    // MARK: - 写库与撤销

    private var lastBatchCanUndo: Bool {
        lastRecordedBatch != nil && lastImportedCount > 0
    }

    private func resolvedDefaultAccount(in accounts: [Account], bookId: UUID) -> Account? {
        let pool = accounts.filter { $0.bookId == bookId && $0.deletedAt == nil && !$0.isArchived && !$0.isSystem }
        if let chosen = selectedDefaultAccountId, let hit = pool.first(where: { $0.id == chosen }) { return hit }
        if let initial = initialDefaultAccountId, let hit = pool.first(where: { $0.id == initial }) { return hit }
        return AccountOrdering.forPicker(pool).first
    }

    private func confirmImport() {
        guard !isImporting else { return }
        let storeAccounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let storeCategories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let bookId = bookIdOverride ?? BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && !$0.isArchived })?.id
            ?? storeAccounts.first(where: { $0.deletedAt == nil && !$0.isSystem })?.bookId

        guard let bookId, let defaultAccount = resolvedDefaultAccount(in: storeAccounts, bookId: bookId) else {
            errorText = "没有可用的当前账本或默认账户，请返回第 1 步选择账本与账户。"
            showErrorAlert = true
            return
        }

        let targetItems = willImportItems
        guard !targetItems.isEmpty else {
            errorText = "当前没有勾选导入的记录。"
            showErrorAlert = true
            return
        }

        isImporting = true
        defer { isImporting = false }

        let rowsToImport: [ImportService.ExternalBillRow] = targetItems.map { item in
            var catOverride = item.row.categoryIdOverride
            if item.didEditCategory {
                if let cid = item.predictedCategoryId,
                   storeCategories.contains(where: { $0.id == cid && $0.bookId == bookId && $0.deletedAt == nil }) {
                    catOverride = cid
                } else if let realCat = storeCategories.first(where: {
                    $0.bookId == bookId && $0.name == item.predictedCategoryName
                        && $0.deletedAt == nil && !$0.isArchived
                }) {
                    catOverride = realCat.id
                } else {
                    catOverride = nil
                }
            }
            return item.toExternalBillRow(categoryOverride: catOverride)
        }

        let skippedBySwitch = items.filter { $0.isTransferLike && !importTransfers && !$0.isHardDuplicate }.count

        do {
            let detailed = try ImportService.importRowsDetailed(
                rowsToImport,
                skippedNeutral: skippedNeutralCount + skippedBySwitch,
                defaultAccountId: defaultAccount.id,
                bookId: bookId,
                context: context,
                importTransfersAsTransfer: true
            )
            let summary = detailed.summary
            let insertedTxns = detailed.insertedTxns

            if !insertedTxns.isEmpty {
                let batch = ImportBatch(
                    sourceName: inputSourceName.isEmpty ? "账单导入" : inputSourceName,
                    txnIds: insertedTxns.map(\.id),
                    snapshots: insertedTxns.map { ImportBatch.TxnSnapshot(txn: $0) },
                    calibrationAbsorptions: summary.calibrationAbsorptions.isEmpty ? nil : summary.calibrationAbsorptions
                )
                ImportBatchStore.record(batch)
                lastRecordedBatch = batch
            } else {
                lastRecordedBatch = nil
            }
            lastImportedCount = insertedTxns.count

            var expenseCount = 0
            var expenseMinor: Int64 = 0
            var incomeCount = 0
            var incomeMinor: Int64 = 0
            for txn in insertedTxns {
                if txn.type == .expense {
                    expenseCount += 1
                    expenseMinor += txn.amountMinor
                } else if txn.type == .income {
                    incomeCount += 1
                    incomeMinor += txn.amountMinor
                }
            }
            ImportReceipt(
                importedAt: Date(),
                sourceName: inputSourceName.isEmpty ? "账单" : inputSourceName,
                inserted: summary.inserted,
                skippedDuplicate: summary.skippedDuplicate + items.filter(\.isHardDuplicate).count,
                skippedNeutral: summary.skippedNeutral,
                expenseCount: expenseCount,
                expenseMinor: expenseMinor,
                incomeCount: incomeCount,
                incomeMinor: incomeMinor,
                accountsCreated: summary.accountsCreated
            ).save()

            var message = summary.description
            message += "\n其中支出 \(expenseCount) 笔 \(Money.format(expenseMinor))，收入 \(incomeCount) 笔 \(Money.format(incomeMinor))。"
            if !summary.calibrationAbsorptions.isEmpty {
                message += "\n早于校准时间的补录已并入校准差额，当前余额保持校准值。"
            }
            resultText = message
            onImportCompleted?(insertedTxns.count)
            Haptics.success()
            showResultAlert = true
        } catch {
            errorText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Haptics.warning()
            showErrorAlert = true
        }
    }

    private func undoLastImport() {
        guard let batch = lastRecordedBatch else { return }
        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let outcome = ImportBatchStore.undoDetailed(
            batchId: batch.id,
            context: context,
            accounts: accounts
        )
        lastRecordedBatch = nil
        resultText = "已撤销 \(outcome.revoked) 笔导入流水（移入回收站）"
            + (outcome.skippedEdited > 0 ? "，\(outcome.skippedEdited) 笔已手工修改未撤回" : "")
        onImportCompleted?(0)
        // 立即再弹一次结果提示告知撤销完成
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            showResultAlert = true
        }
    }
}

// MARK: - 预览改分类 Sheet（单条 / 批量共用）

private struct ImportPreviewCategorySheet: View {
    @Environment(\.dismiss) private var dismiss
    let initialKind: CategoryKind
    let initialCategoryId: UUID?
    let categories: [Category]
    let onConfirm: (UUID, Bool) -> Void

    @State private var pickedCategoryId: UUID?
    @State private var selectedKind: CategoryKind
    @State private var rememberRule = false

    init(initialKind: CategoryKind, initialCategoryId: UUID? = nil, categories: [Category], onConfirm: @escaping (UUID, Bool) -> Void) {
        self.initialKind = initialKind
        self.initialCategoryId = initialCategoryId
        self.categories = categories
        self.onConfirm = onConfirm
        let activeCats = categories.filter { $0.deletedAt == nil && !$0.isArchived }
        let initialCat: Category? = {
            guard let cid = initialCategoryId else { return nil }
            return activeCats.first { $0.id == cid }
        }()
        let effectiveKind = initialCat?.kind ?? initialKind
        let effectivePick: UUID? = {
            if let cat = initialCat, cat.kind == effectiveKind { return cat.id }
            return nil
        }()
        _selectedKind = State(initialValue: effectiveKind)
        _pickedCategoryId = State(initialValue: effectivePick)
    }

    private var pool: [Category] {
        categories
            .filter { $0.kind == selectedKind && $0.deletedAt == nil && !$0.isArchived }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("修改分类", mode: .sheet)

                VStack(spacing: Theme.Spacing.m) {
                    LedgerSegmentedControl(
                        options: [
                            LedgerSegmentedOption(value: CategoryKind.expense, title: "支出分类"),
                            LedgerSegmentedOption(value: CategoryKind.income, title: "收入分类")
                        ],
                        selection: $selectedKind
                    )
                    .padding(.horizontal, Theme.Spacing.l)

                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(Array(pool.enumerated()), id: \.element.id) { index, category in
                                    Button {
                                        pickedCategoryId = category.id
                                    } label: {
                                        HStack(spacing: Theme.Spacing.m) {
                                            CategoryIconView(category: category, size: 34)
                                            Text(category.name)
                                                .font(Theme.Fonts.rowTitle)
                                                .foregroundStyle(.primary)
                                            Spacer(minLength: 0)
                                            if pickedCategoryId == category.id {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(Theme.accent)
                                            }
                                        }
                                        .padding(.horizontal, Theme.Spacing.l)
                                        .frame(minHeight: 50)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .id(category.id)
                                    if index < pool.count - 1 {
                                        LedgerHairline(leading: 60)
                                    }
                                }
                            }
                            .cardStyle(padding: 0)
                            .padding(.horizontal, Theme.Spacing.l)
                        }
                        .onAppear {
                            if let id = pickedCategoryId {
                                proxy.scrollTo(id, anchor: .center)
                            }
                        }
                    }

                    VStack(spacing: Theme.Spacing.s) {
                        Toggle("记住商户分类规则", isOn: $rememberRule)
                            .font(Theme.Fonts.footnote)
                            .tint(Theme.accent)
                        Button("保存修改") {
                            guard let id = pickedCategoryId else { return }
                            onConfirm(id, rememberRule)
                            dismiss()
                        }
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Theme.accentSolid, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                        .disabled(pickedCategoryId == nil)
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.bottom, Theme.Spacing.m)
                }
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: selectedKind) { _, _ in
                if let id = pickedCategoryId, !pool.contains(where: { $0.id == id }) {
                    pickedCategoryId = nil
                }
            }
        }
    }
}
