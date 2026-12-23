import SwiftUI
import SwiftData

/// 月度预算：总预算 + 分类预算，花费按流水实时算。
struct BudgetView: View {
    @Environment(\.modelContext) private var context
    @Query private var budgets: [Budget]
    @Query private var txns: [Txn]
    @Query private var categories: [Category]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var editing: Budget?
    @State private var showingNew = false
    @State private var pendingDeleteIDs: [UUID] = []
    @State private var showDeleteConfirm = false

    private var liveBudgets: [Budget] {
        budgets.filter { $0.deletedAt == nil && BookScope.matches($0.bookId, raw: currentBookRaw) }
    }

    private var liveTxns: [Txn] {
        txns.filter { $0.deletedAt == nil && BookScope.matches($0.bookId, raw: currentBookRaw) }
    }

    private var expenseCategories: [Category] {
        categories
            .filter { $0.deletedAt == nil && $0.kind == .expense && BookScope.matches($0.bookId, raw: currentBookRaw) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var period: DateInterval { BudgetService.monthRange(for: Date()) }

    private var rows: [BudgetProgress] {
        BudgetService.progress(budgets: liveBudgets, txns: liveTxns, period: period)
    }

    private var totalSpent: Int64 { BudgetService.spent(categoryId: nil, txns: liveTxns, period: period) }

    var body: some View {
        let rows = self.rows
        let categoriesById = Dictionary(uniqueKeysWithValues: expenseCategories.map { ($0.id, $0) })
        let budgetsById = Dictionary(uniqueKeysWithValues: liveBudgets.map { ($0.id, $0) })
        // 本页从「今天」首页和「设置 → 预算」两处 push 进来，不再自包 NavigationStack：
        // 栈里套栈在真机上会先闪回根页、再点直接闪退；返回按钮由外层导航栈的系统导航栏提供。
        return List {
                if rows.isEmpty {
                    Section {
                        onboarding
                            .listRowBackground(Color.clear)
                    }
                } else {
                    Section {
                        overview(rows: rows)
                            .listRowBackground(Color.clear)
                    }

                    Section("本月预算") {
                        ForEach(rows) { row in
                            budgetRow(row, categoriesById: categoriesById, budgetsById: budgetsById)
                        }
                        .onDelete(perform: requestDelete)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .listSectionSpacing(Theme.Layout.sectionSpacing)
            .confirmationDialog(
                "删除这条预算？",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) { confirmDelete() }
                Button("取消", role: .cancel) { pendingDeleteIDs = [] }
            } message: {
                Text("删除后本月不再跟踪这项预算；已记的流水不会受影响。")
            }
            .navigationTitle("预算")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingNew = true
                    } label: {
                        Image(systemName: "plus").toolbarCapsuleLabel()
                    }
                    .accessibilityLabel("新增预算")
                }
            }
            .sheet(isPresented: $showingNew) {
                BudgetEditSheet(categories: expenseCategories, budget: nil) { _ in }
            }
            .sheet(item: $editing) { budget in
                BudgetEditSheet(categories: expenseCategories, budget: budget) { _ in }
            }
    }

    private func overview(rows: [BudgetProgress]) -> some View {
        let totalLimit = rows.filter { $0.categoryId == nil }.reduce(0) { $0 + $1.limitMinor }
        let projected = BudgetService.projected(spent: totalSpent, period: period)
        let ratio = totalLimit > 0 ? min(1.0, Double(totalSpent) / Double(totalLimit)) : 0
        let overBudget = totalLimit > 0 && totalSpent > totalLimit
        return HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("本月已花")
                            .font(Theme.Fonts.footnoteStrong)
                            .tracking(0.4)
                            .foregroundStyle(Theme.textSecondary)
                        HeroAmountText(text: Money.format(totalSpent))
                    }
                    Spacer()
                    if totalLimit > 0 {
                        ZStack {
                            Circle()
                                .stroke(Theme.divider, lineWidth: 7)
                            Circle()
                                .trim(from: 0, to: ratio)
                                .stroke(overBudget ? Theme.danger : Theme.accent,
                                        style: StrokeStyle(lineWidth: 7, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Text(String(format: "%.0f%%", ratio * 100))
                                .font(Theme.Fonts.footnoteStrong)
                                .foregroundStyle(.primary)
                        }
                        .frame(width: 62, height: 62)
                    }
                }

                if totalLimit > 0 {
                    HStack(alignment: .top, spacing: Theme.Spacing.s) {
                        HeroMetric(title: "总预算", value: Money.format(totalLimit))
                        HeroMetric(title: overBudget ? "超出" : "剩余",
                                   value: Money.format(overBudget ? totalSpent - totalLimit : totalLimit - totalSpent))
                        HeroMetric(title: "月底预计", value: Money.format(projected))
                    }
                } else {
                    Text("还没有设置总预算，加一个就能看到节奏与预警。")
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
    }

    /// 首次使用：一句话说清能做什么，主按钮直接开预算编辑器。
    private var onboarding: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(spacing: Theme.Spacing.m) {
                LedgerIconTile(symbol: "chart.pie.fill", tint: Theme.accent, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text("先给这个月定个数")
                        .font(Theme.Fonts.cardTitle)
                    Text("设了预算才能看到进度环、剩余额度和月底预计。")
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button {
                showingNew = true
                Haptics.selection()
            } label: {
                Text("设置本月总预算")
                    .font(Theme.Fonts.bodyStrong)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
            }
            .buttonStyle(.plain)
            .background(Theme.accentSolid, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))

            Text("也可以只给某几个分类设上限，比如餐饮、通勤。")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ledgerSurface()
    }

    private func budgetRow(
        _ row: BudgetProgress,
        categoriesById: [UUID: Category],
        budgetsById: [UUID: Budget]
    ) -> some View {
        let title = row.categoryId == nil
            ? "全部支出"
            : (row.categoryId.flatMap { categoriesById[$0]?.name } ?? "已删除分类")

        return Button {
            editing = budgetsById[row.budgetId]
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title)
                        .font(Theme.Fonts.rowTitleStrong)
                    Spacer()
                    Text("\(Money.format(row.spentMinor)) / \(Money.format(row.limitMinor))")
                        .font(Theme.Fonts.footnote)
                        .monospacedDigit()
                        .foregroundStyle(row.isOverBudget ? Theme.warning : Theme.textSecondary)
                }
                ProgressView(value: min(1, row.usedRatio))
                    .tint(row.isOverBudget ? Theme.warning : Theme.accent)
                if row.isOverBudget {
                    Text("超支 \(Money.format(row.spentMinor - row.limitMinor))")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.warning)
                } else {
                    Text("还剩 \(Money.format(row.remainingMinor))")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }

    private func requestDelete(at offsets: IndexSet) {
        pendingDeleteIDs = offsets.compactMap { index in
            index < rows.count ? rows[index].budgetId : nil
        }
        guard !pendingDeleteIDs.isEmpty else { return }
        showDeleteConfirm = true
    }

    private func confirmDelete() {
        let ids = Set(pendingDeleteIDs)
        pendingDeleteIDs = []
        let deleted = liveBudgets.filter { ids.contains($0.id) }
        for budget in deleted {
            budget.deletedAt = Date()
            budget.updatedAt = Date()
        }
        guard PersistenceGuard.save(context, "删除预算") else { return }
        NotificationService.reschedule(context: context)
        Haptics.warning()
        if !deleted.isEmpty {
            UndoCenter.shared.offer(message: "已删除 \(deleted.count) 个预算") {
                for budget in deleted {
                    budget.deletedAt = nil
                    budget.updatedAt = Date()
                }
                guard PersistenceGuard.save(context, "撤销删除预算") else { return }
                NotificationService.reschedule(context: context)
            }
        }
    }
}

/// 新增/编辑预算。金额按 `Money.parse` 解析，遵循「金额一律 Int64 分」。
struct BudgetEditSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var budgets: [Budget]
    @Query private var books: [Book]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    let categories: [Category]
    let budget: Budget?
    let onSaved: (Budget) -> Void

    @State private var categoryId: UUID?
    @State private var amountText = ""
    @State private var saveError: String?

    private var canSave: Bool {
        guard let amount = Money.parse(amountText) else { return false }
        return amount > 0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("范围", selection: $categoryId) {
                        Text("全部支出").tag(UUID?.none)
                        ForEach(categories) { category in
                            Text(category.name).tag(UUID?.some(category.id))
                        }
                    }
                    TextField("每月上限", text: $amountText)
                        .keyboardType(.decimalPad)
                } footer: {
                    Text("上限按月循环，不需要每月重设。")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .navigationTitle(budget == nil ? "新增预算" : "编辑预算")
            .navigationBarTitleDisplayMode(.inline)
            .alert(
                "无法保存预算",
                isPresented: Binding(
                    get: { saveError != nil },
                    set: { if !$0 { saveError = nil } }
                )
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(!canSave)
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard let budget else { return }
        categoryId = budget.categoryId
        amountText = Money.formatPlain(budget.limitMinor)
    }

    private func save() {
        guard let amount = Money.parse(amountText), amount > 0 else { return }

        if let budget {
            budget.categoryId = categoryId
            budget.limitMinor = amount
            budget.updatedAt = Date()
            guard PersistenceGuard.save(context, "保存预算") else {
                saveError = "保存失败，已恢复修改前的预算，请重试。"
                return
            }
            NotificationService.reschedule(context: context)
            onSaved(budget)
            dismiss()
            return
        }

        guard let current = BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
            ?? UUID(uuidString: currentBookRaw) else {
            saveError = "当前没有可用账本，请先到 设置 → 账本管理 新建账本。"
            return
        }
        // 同一范围只保留一条预算：已存在就改上限，避免两条「全部支出」叠加。
        if let existing = budgets.first(where: {
            $0.deletedAt == nil && $0.bookId == current && $0.categoryId == categoryId
        }) {
            existing.limitMinor = amount
            existing.updatedAt = Date()
            guard PersistenceGuard.save(context, "保存预算") else {
                saveError = "保存失败，已恢复修改前的预算，请重试。"
                return
            }
            NotificationService.reschedule(context: context)
            onSaved(existing)
            Haptics.success()
            dismiss()
            return
        }
        let created = Budget(bookId: current, categoryId: categoryId, limitMinor: amount)
        context.insert(created)
        guard PersistenceGuard.save(context, "保存预算") else {
            saveError = "保存失败，预算没有写入，请重试。"
            return
        }
        NotificationService.reschedule(context: context)
        onSaved(created)
        Haptics.success()
        dismiss()
    }
}
