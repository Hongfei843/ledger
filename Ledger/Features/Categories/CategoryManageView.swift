import SwiftUI
import SwiftData

struct CategoryManageView: View {
    var headerMode: LedgerHeaderMode = .push
    @Environment(\.modelContext) private var context
    @Query private var categories: [Category]
    @Query private var books: [Book]
    @Query private var txns: [Txn]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var editing: Category?
    @State private var showNew = false
    @State private var archiveTarget: Category?
    @State private var showArchiveConfirm = false
    @State private var isSorting = false
    @State private var sortMode: CategorySortMode = CategorySortPreference.mode()

    @State private var usageCache: [UUID: Int] = [:]
    @State private var monthAmountCache: [UUID: Int64] = [:]
    @State private var sortFrequency: [UUID: Int] = [:]

    /// 只算一次，避免每次渲染都扫全表
    private var usage: [UUID: Int] { usageCache }

    private var expense: [Category] {
        let base = categories.filter {
            $0.deletedAt == nil && !$0.isArchived && $0.kind == .expense && BookScope.matches($0.bookId, raw: currentBookRaw)
        }
        return CategorySortPreference.sortedCategories(
            base,
            mode: isSorting ? .fixed : sortMode,
            usageCounts: sortFrequency
        )
    }

    private var income: [Category] {
        let base = categories.filter {
            $0.deletedAt == nil && !$0.isArchived && $0.kind == .income && BookScope.matches($0.bookId, raw: currentBookRaw)
        }
        return CategorySortPreference.sortedCategories(
            base,
            mode: isSorting ? .fixed : sortMode,
            usageCounts: sortFrequency
        )
    }

    private var archived: [Category] {
        categories
            .filter { $0.deletedAt == nil && $0.isArchived && BookScope.matches($0.bookId, raw: currentBookRaw) }
            .sorted { $0.name < $1.name }
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("分类管理", mode: headerMode) {
                HStack(spacing: Theme.Spacing.s) {
                    if isSorting {
                        Button("完成") { isSorting = false }
                            .buttonStyle(.plain)
                            .ledgerHeaderCapsule()
                    } else {
                        Button("排序") { beginSorting() }
                            .buttonStyle(.plain)
                            .ledgerHeaderCapsule()
                        LedgerIconButton(systemName: "plus", label: "新建分类") { showNew = true }
                    }
                }
            }

            sortModeBar

            List {
                section(title: "支出分类", items: expense)
                section(title: "收入分类", items: income)

                if !isSorting && !archived.isEmpty {
                    Section("已归档") {
                        ForEach(archived, id: \.id) { category in
                            HStack {
                                CategoryIconView(category: category, size: 24)
                                Text(category.name)
                                    .foregroundStyle(Theme.textSecondary)
                                Spacer()
                                Button("恢复") {
                                    category.isArchived = false
                                    category.updatedAt = Date()
                                    PersistenceGuard.save(context, "分类管理")
                                }
                                .font(.caption)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .ledgerTabBarClearance()
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            sortMode = CategorySortPreference.mode()
            reloadUsage()
        }
        .onChange(of: usageRefreshKey) { _, _ in reloadUsage() }
        .confirmationDialog(
            "归档这个分类？",
            isPresented: $showArchiveConfirm,
            titleVisibility: .visible
        ) {
            Button("归档", role: .destructive) { confirmArchive() }
            Button("取消", role: .cancel) { archiveTarget = nil }
        } message: {
            Text("归档后不再出现在记账分类里；历史流水和统计仍保留，可在「已归档」恢复。")
        }
        .sheet(isPresented: $showNew) {
            CategoryEditSheet(category: nil)
                .presentationDetents([.medium])
        }
        .sheet(item: $editing) { category in
            CategoryEditSheet(category: category)
                .presentationDetents([.medium])
        }
    }

    // MARK: - 排序方式切换与手动排序行

    private var sortModeBar: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.s) {
                Text("分类排序方式")
                    .font(Theme.Fonts.footnoteStrong)
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: Theme.Spacing.s)
                Text(sortHintText)
                    .font(Theme.Fonts.micro)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            LedgerSegmentedControl(
                options: [
                    LedgerSegmentedOption(value: CategorySortMode.fixed, title: "固定顺序"),
                    LedgerSegmentedOption(value: CategorySortMode.smartOnOpen, title: "常用前置"),
                    LedgerSegmentedOption(value: CategorySortMode.custom, title: "手动排序")
                ],
                selection: $sortMode,
                onSelect: handleSortModeSelect
            )
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.pageBackground)
    }

    private var sortHintText: String {
        if isSorting { return "点上下按钮调整，自动保存" }
        switch sortMode {
        case .fixed: return "位置固定，养肌肉记忆"
        case .smartOnOpen: return "近 90 天常用分类靠前"
        case .custom: return "按你的自定义顺序"
        }
    }

    private func section(title: String, items: [Category]) -> some View {
        Section(title) {
            ForEach(items, id: \.id) { category in
                if isSorting {
                    sortingRow(category: category, items: items)
                } else {
                    normalRow(category: category)
                }
            }
        }
    }

    private func sortingRow(category: Category, items: [Category]) -> some View {
        let index = items.firstIndex(where: { $0.id == category.id }) ?? 0
        let canMoveUp = index > 0
        let canMoveDown = index < items.count - 1

        return HStack(spacing: Theme.Spacing.s) {
            CategoryIconView(category: category, size: 32)
            Text(category.name)
                .font(Theme.Fonts.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: Theme.Spacing.s)

            Button {
                _ = Self.moveCategory(category, by: -1, within: items, context: context)
            } label: {
                sortArrowIcon(systemName: "chevron.up", enabled: canMoveUp)
            }
            .buttonStyle(.plain)
            .disabled(!canMoveUp)
            .accessibilityLabel("上移 \(category.name)")

            Button {
                _ = Self.moveCategory(category, by: 1, within: items, context: context)
            } label: {
                sortArrowIcon(systemName: "chevron.down", enabled: canMoveDown)
            }
            .buttonStyle(.plain)
            .disabled(!canMoveDown)
            .accessibilityLabel("下移 \(category.name)")
        }
        .frame(minHeight: 44)
    }

    private func sortArrowIcon(systemName: String, enabled: Bool) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(enabled ? Theme.accent : Theme.textTertiary)
            .frame(width: 32, height: 32)
            .background(Theme.cardBackground, in: Circle())
            .overlay {
                Circle()
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func normalRow(category: Category) -> some View {
        HStack(spacing: 4) {
            Button {
                editing = category
            } label: {
                HStack(spacing: Theme.Spacing.m) {
                    CategoryIconView(category: category, size: 32)
                    Text(category.name)
                        .font(Theme.Fonts.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: Theme.Spacing.s)
                    let monthAmount = monthAmountCache[category.id] ?? 0
                    let usageCount = usage[category.id] ?? 0
                    if monthAmount > 0 || usageCount > 0 {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(monthAmount > 0 ? Money.format(monthAmount) : "—")
                                .font(Theme.Fonts.footnoteStrong)
                                .monospacedDigit()
                                .foregroundStyle(monthAmount > 0 ? .primary : Theme.textTertiary)
                            Text(usageCount > 0 ? "\(usageCount) 笔" : "本月")
                                .font(Theme.Fonts.micro)
                                .monospacedDigit()
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .fixedSize()
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(monthAmount > 0 ? "本月 \(Money.format(monthAmount)) \(usageCount) 笔" : "本月 \(usageCount) 笔")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)

            NavigationLink {
                CategoryTxnListView(
                    categoryId: category.id,
                    range: DateInterval(
                        start: Date.distantPast,
                        end: Date().addingTimeInterval(86400)
                    ),
                    title: category.name,
                    caliber: .cashFlow
                )
                .hidesLedgerTabBarOnPush()
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 32, height: 32)
                    .background(Theme.accentSoft, in: Circle())
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("查看该分类的条目")
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                archiveTarget = category
                showArchiveConfirm = true
            } label: {
                Text("归档")
            }
        }
    }

    /// 手动上移/下移写回 sortOrder 并持久化为 `.custom`；同时自动把排序模式切到 `.custom`。
    @discardableResult
    static func moveCategory(
        _ category: Category,
        by offset: Int,
        within items: [Category],
        context: ModelContext
    ) -> Bool {
        guard offset != 0, let index = items.firstIndex(where: { $0.id == category.id }) else { return false }
        let targetIndex = index + offset
        guard items.indices.contains(targetIndex) else { return false }

        var reordered = items
        reordered.swapAt(index, targetIndex)
        let now = Date()
        for (order, item) in reordered.enumerated() where item.sortOrder != order {
            item.sortOrder = order
            item.updatedAt = now
        }
        CategorySortPreference.setMode(.custom)
        return PersistenceGuard.save(context, "分类手动排序")
    }

    private func beginSorting() {
        Haptics.selection()
        sortMode = .custom
        CategorySortPreference.setMode(.custom)
        isSorting = true
    }

    private func handleSortModeSelect(_ mode: CategorySortMode) {
        Haptics.selection()
        sortMode = mode
        CategorySortPreference.setMode(mode)
        isSorting = (mode == .custom)
    }

    private var usageRefreshKey: String {
        let live = txns.filter { $0.deletedAt == nil }
        let stamp = live.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        let amount = live.reduce(Int64(0)) { $0 + $1.amountMinor }
        return "\(live.count)-\(stamp)-\(amount)"
    }

    private func reloadUsage() {
        let usage = CategoryUsageService.monthlyUsage(
            txns: txns,
            period: BudgetService.monthRange(for: Date())
        )
        var counts: [UUID: Int] = [:]
        var amounts: [UUID: Int64] = [:]
        for (id, item) in usage {
            counts[id] = item.count
            amounts[id] = item.spentMinor
        }
        usageCache = counts
        monthAmountCache = amounts

        let now = Date()
        if let cutoff = AppCalendar.gregorian.date(byAdding: .day, value: -CategorySortPreference.smartWindowDays, to: now) {
            sortFrequency = CategorySortPreference.usageCounts(txns: txns, since: cutoff, now: now)
        } else {
            sortFrequency = [:]
        }
    }

    private func confirmArchive() {
        guard let category = archiveTarget else { return }
        archiveTarget = nil
        let previousArchived = category.isArchived
        category.isArchived = true
        category.updatedAt = Date()
        guard PersistenceGuard.save(context, "分类管理") else { return }
        Haptics.warning()
        UndoCenter.shared.offer(message: "已归档分类") {
            category.isArchived = previousArchived
            category.updatedAt = Date()
            PersistenceGuard.save(context, "撤销归档分类")
        }
    }
}

struct CategoryEditSheet: View {
    /// nil 表示新建
    let category: Category?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var books: [Book]

    @State private var name = ""
    @State private var emoji = "📦"
    @State private var kind: CategoryKind = .expense

    private let emojiOptions = [
        "🍜", "☕", "🥡", "🥬", "🍎", "🍰", "🍷", "🚇", "🚕", "🚌",
        "⛽", "🅿️", "🛍️", "👕", "💄", "💻", "🧻", "🔨", "🏠", "🏢",
        "💡", "📶", "📱", "🎮", "🎬", "🏃", "💊", "💉", "🩺", "🛡️",
        "📚", "📖", "🎁", "✈️", "🏨", "🐱", "🔔", "🏦", "🧾", "📎",
        "📊", "📦", "💰", "🏆", "🎊", "💼", "📈", "💹", "🧧", "↩️"
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader(category == nil ? "新建分类" : "编辑分类", mode: .sheet) {
                    Button("保存") { save() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule(enabled: !name.trimmingCharacters(in: .whitespaces).isEmpty)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Form {
                    Section("名称") {
                        TextField("分类名", text: $name)
                    }
                    Section("类型") {
                        Picker("类型", selection: $kind) {
                            Text("支出").tag(CategoryKind.expense)
                            Text("收入").tag(CategoryKind.income)
                        }
                        .pickerStyle(.segmented)
                        .disabled(category != nil)
                    }
                    Section("图标") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 8), spacing: 8) {
                            ForEach(emojiOptions, id: \.self) { item in
                                Button {
                                    emoji = item
                                } label: {
                                    Text(item)
                                        .font(.system(size: 20))
                                        .frame(width: 34, height: 34)
                                        .background(
                                            emoji == item ? Theme.accentSoft : Color.clear,
                                            in: Circle()
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear {
                if let category {
                    name = category.name
                    emoji = category.iconEmoji
                    kind = category.kind
                }
            }
        }
    }

    private func save() {
        if let category {
            category.name = name.trimmingCharacters(in: .whitespaces)
            category.iconEmoji = emoji
            category.updatedAt = Date()
        } else {
            let bookId = BookScope.currentId ?? books.first?.id ?? UUID()
            // 新建分类 sortOrder 只看当前账本 + 当前收支类型，避免收入分类把支出 sortOrder 顶到几十开外
            let maxOrder = ((try? context.fetch(FetchDescriptor<Category>())) ?? [])
                .filter { $0.bookId == bookId && $0.kind == kind }
                .map(\.sortOrder)
                .max() ?? -1
            let created = Category(
                bookId: bookId,
                name: name.trimmingCharacters(in: .whitespaces),
                kind: kind,
                iconEmoji: emoji,
                sortOrder: maxOrder + 1
            )
            context.insert(created)
        }
        PersistenceGuard.save(context, "分类管理")
        Haptics.success()
        dismiss()
    }
}
