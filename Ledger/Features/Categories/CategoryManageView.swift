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

    @State private var usageCache: [UUID: Int] = [:]
    @State private var monthAmountCache: [UUID: Int64] = [:]

    /// 只算一次，避免每次渲染都扫全表
    private var usage: [UUID: Int] { usageCache }

    private var expense: [Category] {
        categories
            .filter { $0.deletedAt == nil && !$0.isArchived && $0.kind == .expense && BookScope.matches($0.bookId, raw: currentBookRaw) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var income: [Category] {
        categories
            .filter { $0.deletedAt == nil && !$0.isArchived && $0.kind == .income && BookScope.matches($0.bookId, raw: currentBookRaw) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var archived: [Category] {
        categories
            .filter { $0.deletedAt == nil && $0.isArchived && BookScope.matches($0.bookId, raw: currentBookRaw) }
            .sorted { $0.name < $1.name }
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("分类管理", mode: headerMode) {
                LedgerIconButton(systemName: "plus", label: "新建分类") { showNew = true }
            }
            List {
            section(title: "支出分类", items: expense)
            section(title: "收入分类", items: income)

            if !archived.isEmpty {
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
        .onAppear { reloadUsage() }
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

    private func section(title: String, items: [Category]) -> some View {
        Section(title) {
            ForEach(items, id: \.id) { category in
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
                                // 右列固定两行：本月金额（没有就 —）+ 本月笔数，跨行对齐不跳。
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
        }
    }
    /// 使用次数 / 本月金额的刷新键。
    /// 只用 `txns.count` 覆盖不到原地改金额、改分类、改日期或软删除：所以把未删除条数、
    /// `updatedAt` 时间戳之和与金额之和一起作为键（数据变化时 @Query 会驱动 body 重算）。
    private var usageRefreshKey: String {
        let live = txns.filter { $0.deletedAt == nil }
        let stamp = live.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        let amount = live.reduce(Int64(0)) { $0 + $1.amountMinor }
        return "\(live.count)-\(stamp)-\(amount)"
    }

    /// 统计各分类的本月支出与本月笔数（净额冲减退款，口径见 CategoryUsageService）。
    /// 用 onAppear 同步刷新（而不是异步 task）：首次渲染就带数据，返回本页也不会停留在旧缓存。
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
            let maxOrder = ((try? context.fetch(FetchDescriptor<Category>())) ?? []).map { $0.sortOrder }.max() ?? 0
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
