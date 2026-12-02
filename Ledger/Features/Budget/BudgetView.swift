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

    private var totalLimit: Int64 { rows.filter { $0.categoryId == nil }.reduce(0) { $0 + $1.limitMinor } }
    private var totalSpent: Int64 { BudgetService.spent(categoryId: nil, txns: liveTxns, period: period) }

    var body: some View {
        NavigationStack {
            List {
                if rows.isEmpty && totalLimit == 0 {
                    // 没设过预算时只给一张引导卡：hero + 空态两张卡说的是同一句话，
                    // 叠在一起既占屏又显得没做完。
                    Section {
                        onboarding
                            .listRowBackground(Color.clear)
                    }
                } else {
                    Section {
                        overview
                            .listRowBackground(Color.clear)
                    }
                }

                if rows.isEmpty {
                    if totalLimit > 0 {
                        Section {
                            emptyHint
                                .listRowBackground(Color.clear)
                        }
                    }
                } else {
                    Section("本月预算") {
                        ForEach(rows) { row in
                            budgetRow(row)
                        }
                        .onDelete(perform: delete)
                    }
                }
            }
            .listStyle(.insetGrouped)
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
    }

    private var overview: some View {
        let projected = BudgetService.projected(spent: totalSpent, period: period)
        let ratio = totalLimit > 0 ? min(1.0, Double(totalSpent) / Double(totalLimit)) : 0
        let overBudget = totalLimit > 0 && totalSpent > totalLimit
        return VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("本月已花")
                        .font(.caption.weight(.semibold))
                        .tracking(1.1)
                        .foregroundStyle(.white.opacity(0.72))
                    Text(Money.format(totalSpent))
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                Spacer()
                if totalLimit > 0 {
                    ZStack {
                        Circle()
                            .stroke(.white.opacity(0.22), lineWidth: 7)
                        Circle()
                            .trim(from: 0, to: ratio)
                            .stroke(overBudget ? Theme.danger : Color.white,
                                    style: StrokeStyle(lineWidth: 7, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text(String(format: "%.0f%%", ratio * 100))
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 62, height: 62)
                }
            }

            if totalLimit > 0 {
                HStack(spacing: Theme.Spacing.s) {
                    overviewChip("总预算", Money.format(totalLimit))
                    overviewChip(overBudget ? "超出" : "剩余",
                                 Money.format(overBudget ? totalSpent - totalLimit : totalLimit - totalSpent))
                    overviewChip("月底预计", Money.format(projected))
                }
            } else {
                Text("还没有设置总预算，加一个就能看到节奏与预警。")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.78))
            }
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.heroGradient, in: RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
    }

    private func overviewChip(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.62))
            Text(value)
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 首次使用：一句话说清能做什么，主按钮直接开预算编辑器。
    private var onboarding: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack(spacing: Theme.Spacing.m) {
                LedgerIconTile(symbol: "chart.pie.fill", tint: Theme.accent, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text("先给这个月定个数")
                        .font(.headline)
                    Text("设了预算才能看到进度环、剩余额度和月底预计。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button {
                showingNew = true
                Haptics.selection()
            } label: {
                Text("设置本月总预算")
                    .font(.callout.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))

            Text("也可以只给某几个分类设上限，比如餐饮、通勤。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(Theme.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ledgerSurface()
    }

    private var emptyHint: some View {
        VStack(spacing: Theme.Spacing.s) {
            Image(systemName: "chart.pie")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(Theme.accent)
            Text("还没有设置预算")
                .font(.subheadline.weight(.medium))
            Text("设置一个总预算，或给某几个分类单独限额。超支和月底预计都会实时算出来。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Spacing.xl)
    }

    private func budgetRow(_ row: BudgetProgress) -> some View {
        let title = row.categoryId == nil
            ? "全部支出"
            : (categories.first(where: { $0.id == row.categoryId })?.name ?? "已删除分类")

        return Button {
            editing = liveBudgets.first(where: { $0.id == row.budgetId })
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(Money.format(row.spentMinor)) / \(Money.format(row.limitMinor))")
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(row.isOverBudget ? Theme.warning : .secondary)
                }
                ProgressView(value: min(1, row.usedRatio))
                    .tint(row.isOverBudget ? Theme.warning : Theme.accent)
                if row.isOverBudget {
                    Text("超支 \(Money.format(row.spentMinor - row.limitMinor))")
                        .font(.caption2)
                        .foregroundStyle(Theme.warning)
                } else {
                    Text("还剩 \(Money.format(row.remainingMinor))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            guard index < rows.count else { continue }
            let budgetId = rows[index].budgetId
            guard let budget = liveBudgets.first(where: { $0.id == budgetId }) else { continue }
            budget.deletedAt = Date()
            budget.updatedAt = Date()
        }
        PersistenceGuard.save(context, "删除预算")
        NotificationService.reschedule(context: context)
    }
}

/// 新增/编辑预算。金额按 `Money.parse` 解析，遵循「金额一律 Int64 分」。
struct BudgetEditSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    let categories: [Category]
    let budget: Budget?
    let onSaved: (Budget) -> Void

    @State private var categoryId: UUID?
    @State private var amountText = ""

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
            .navigationTitle(budget == nil ? "新增预算" : "编辑预算")
            .navigationBarTitleDisplayMode(.inline)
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
            PersistenceGuard.save(context, "保存预算")
            NotificationService.reschedule(context: context)
            onSaved(budget)
            dismiss()
            return
        }

        guard let current = UUID(uuidString: currentBookRaw) else { return }
        let created = Budget(bookId: current, categoryId: categoryId, limitMinor: amount)
        context.insert(created)
        PersistenceGuard.save(context, "保存预算")
        NotificationService.reschedule(context: context)
        onSaved(created)
        Haptics.success()
        dismiss()
    }
}
