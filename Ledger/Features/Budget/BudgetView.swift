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
                Section {
                    overview
                        .listRowBackground(Color.clear)
                }

                if rows.isEmpty {
                    Section {
                        emptyHint
                            .listRowBackground(Color.clear)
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
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("本月已花")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(Money.format(totalSpent))
                .font(Theme.Fonts.amountL)
                .monospacedDigit()
            if totalLimit > 0 {
                Text("总预算 \(Money.format(totalLimit)) · 剩余 \(Money.format(max(0, totalLimit - totalSpent)))")
                    .font(.footnote)
                    .foregroundStyle(totalSpent > totalLimit ? Theme.warning : .secondary)
            } else {
                Text("还没设总预算，加一条就能看到每月可用额度。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.l)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }

    private var emptyHint: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text("还没有预算")
                .font(.subheadline.weight(.medium))
            Text("给「餐饮」这种每月都花的分类设个上限，超了会在设置页显示红色。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, Theme.Spacing.s)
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
