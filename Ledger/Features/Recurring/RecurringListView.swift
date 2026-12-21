import SwiftUI
import SwiftData

struct RecurringListView: View {
    @Environment(\.modelContext) private var context
    @Query private var rules: [RecurringRule]
    @State private var showNew = false
    @State private var editing: RecurringRule?
    @State private var deleteTarget: RecurringRule?
    @State private var showDeleteConfirm = false

    private var activeRules: [RecurringRule] {
        rules
            .filter {
                $0.deletedAt == nil
                    && (BookScope.currentId == nil || $0.bookId == BookScope.currentId)
            }
            .sorted { $0.nextDate < $1.nextDate }
    }

    /// 每月固定支出/收入：周期规则都是「每月固定」性质，先给一个总数，
    /// 用户才知道自己把多少生活费锁死了。
    private var monthlyFixed: (expense: Int64, income: Int64, paused: Int) {
        var expense: Int64 = 0
        var income: Int64 = 0
        var paused = 0
        for rule in activeRules {
            if rule.isPaused { paused += 1; continue }
            switch rule.templateType {
            case .expense: expense += rule.amountMinor
            case .income: income += rule.amountMinor
            default: break
            }
        }
        return (expense, income, paused)
    }

    /// 按「下次执行」分三段，比一条长列表更容易扫。
    private enum DueBucket: String, CaseIterable, Identifiable {
        case thisWeek = "本周内"
        case thisMonth = "本月内"
        case later = "更晚"

        var id: String { rawValue }
    }

    private func bucket(of rule: RecurringRule) -> DueBucket {
        let calendar = AppCalendar.gregorian
        let now = Date()
        if rule.nextDate < calendar.date(byAdding: .day, value: 7, to: now) ?? now { return .thisWeek }
        if rule.nextDate < calendar.date(byAdding: .month, value: 1, to: now) ?? now { return .thisMonth }
        return .later
    }

    /// 注意：参数别叫 bucket——它会遮住同名的 bucket(of:)，
    /// 编译器会报 "cannot call value of non-function type DueBucket"。
    private func rules(in due: DueBucket) -> [RecurringRule] {
        activeRules.filter { bucket(of: $0) == due }
    }

    var body: some View {
        List {
            if !activeRules.isEmpty {
                Section {
                    // hero 在 List 行里天然比卡片窄一圈（行内边距 + 自身留白），
                    // 这里按「内嵌横幅」处理，不再追和卡片等宽。
                    fixedSummary
                        .listRowBackground(Color.clear)
                }
            }

            if activeRules.isEmpty {
                Section {
                    PremiumEmptyState(
                        systemImage: "arrow.triangle.2.circlepath",
                        title: "还没有周期记账",
                        message: "把房租、订阅、还款这类固定收支设成周期规则，打开 App 会自动补记。",
                        actionTitle: "新建周期规则",
                        action: { showNew = true }
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: Theme.Spacing.l, leading: 0, bottom: Theme.Spacing.l, trailing: 0))
                } footer: {
                    Text(footnoteText)
                }
            } else {
                ForEach(DueBucket.allCases) { bucket in
                    let items = rules(in: bucket)
                    if !items.isEmpty {
                        Section(bucket.rawValue) {
                            ForEach(items, id: \.id) { rule in
                                ruleRow(rule)
                            }
                        }
                    }
                }

                Section {
                } footer: {
                    Text(footnoteText)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.pageBackground)
        .ledgerTabBarClearance()
        .confirmationDialog(
            "删除这条周期规则？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) { confirmDelete() }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("删除后不再自动补记；已经生成的历史流水会保留。")
        }
        .navigationTitle("周期记账")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showNew = true } label: { Image(systemName: "plus").toolbarCapsuleLabel() }
            }
        }
        .sheet(isPresented: $showNew) {
            RecurringEditView(rule: nil)
        }
        .sheet(item: $editing) { rule in
            RecurringEditView(rule: rule)
        }
    }

    private let footnoteText = "开启「自动生成」后，每次打开 App 会把到今天为止该记的都补上（单次最多 40 条）。适合房租、订阅、还款、公积金缴存这类固定支出。"

    /// 一条规则的完整交互（点按编辑 + 左滑删除/暂停）。
    @ViewBuilder
    private func ruleRow(_ rule: RecurringRule) -> some View {
        Button {
            editing = rule
        } label: {
            row(rule)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleteTarget = rule
                showDeleteConfirm = true
            } label: {
                Text("删除")
            }
            Button {
                rule.isPaused.toggle()
                rule.updatedAt = Date()
                PersistenceGuard.save(context, "周期记账")
                NotificationService.reschedule(context: context)
            } label: {
                Text(rule.isPaused ? "启用" : "暂停")
            }
            .tint(Theme.warning)
        }
    }

    private func confirmDelete() {
        guard let rule = deleteTarget else { return }
        deleteTarget = nil
        rule.deletedAt = Date()
        rule.updatedAt = Date()
        guard PersistenceGuard.save(context, "周期记账") else { return }
        NotificationService.reschedule(context: context)
        Haptics.warning()
        UndoCenter.shared.offer(message: "已删除周期规则") {
            rule.deletedAt = nil
            rule.updatedAt = Date()
            guard PersistenceGuard.save(context, "撤销删除周期规则") else { return }
            NotificationService.reschedule(context: context)
        }
    }

    /// 每月被周期规则锁死的钱：支出、收入、暂停条数。
    private var fixedSummary: some View {
        let fixed = monthlyFixed
        return HeroCard {
            HStack(alignment: .top, spacing: Theme.Spacing.l) {
                HeroMetric(title: "每月固定支出", value: Money.format(fixed.expense))
                HeroMetric(title: "每月固定收入", value: Money.format(fixed.income))
                if fixed.paused > 0 {
                    Text("\(fixed.paused) 条已暂停")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.top, 2)
                }
            }
        }
    }

    private func row(_ rule: RecurringRule) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(rule.title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Spacer()
                Text(Money.format(rule.amountMinor))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            HStack {
                Text("\(rule.frequency.displayName) · \(rule.templateType.displayName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(rule.isPaused ? "已暂停" : "下次 \(DateFormatter.ledgerShort.string(from: rule.nextDate))")
                    .font(.caption2)
                    .foregroundStyle(rule.isPaused ? .secondary : Theme.accent)
            }
            if !rule.autoCreate {
                Text("未开启自动生成")
                    .font(.caption2)
                    .foregroundStyle(Theme.warning)
            }
        }
        .padding(.vertical, 2)
    }
}

struct RecurringEditView: View {
    let rule: RecurringRule?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var accounts: [Account]
    @Query private var categories: [Category]
    @Query private var books: [Book]

    @State private var title = ""
    @State private var type: TxnType = .expense
    @State private var amountText = ""
    @State private var accountId: UUID?
    @State private var categoryId: UUID?
    @State private var frequency: RecurrenceFrequency = .monthly
    @State private var startDate = Date()
    @State private var autoCreate = true
    @State private var note = ""

    private var targetBookId: UUID? {
        BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
    }

    private var selectableAccounts: [Account] {
        accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && $0.bookId == targetBookId
        }
    }

    private var selectableCategories: [Category] {
        let kind: CategoryKind = type == .income ? .income : .expense
        return categories.filter {
            $0.deletedAt == nil && !$0.isArchived && $0.kind == kind && $0.bookId == targetBookId
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("名称") {
                    TextField("如 房租、视频会员", text: $title)
                }

                Section("金额与类型") {
                    Picker("类型", selection: $type) {
                        Text("支出").tag(TxnType.expense)
                        Text("收入").tag(TxnType.income)
                    }
                    .pickerStyle(.segmented)
                    TextField("金额（元）", text: $amountText)
                        .keyboardType(.decimalPad)
                }

                Section("账户与分类") {
                    Picker("账户", selection: $accountId) {
                        Text("请选择").tag(UUID?.none)
                        ForEach(selectableAccounts, id: \.id) { account in
                            Text(account.displayName).tag(UUID?.some(account.id))
                        }
                    }
                    Picker("分类", selection: $categoryId) {
                        Text("不指定").tag(UUID?.none)
                        ForEach(selectableCategories, id: \.id) { category in
                            Text(category.name).tag(UUID?.some(category.id))
                        }
                    }
                }

                Section("频率") {
                    Picker("频率", selection: $frequency) {
                        ForEach(RecurrenceFrequency.allCases, id: \.self) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    DatePicker("开始日期", selection: $startDate, displayedComponents: .date)
                    Toggle("自动生成", isOn: $autoCreate)
                }

                Section("备注") {
                    TextField("可选", text: $note)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .navigationTitle(rule == nil ? "新建周期记账" : "编辑")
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

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespaces).isEmpty
            && (Money.parse(amountText) ?? 0) > 0
            && accountId != nil
    }

    private func load() {
        guard let rule else {
            accountId = selectableAccounts.first?.id
            return
        }
        title = rule.title
        type = rule.templateType
        amountText = Money.rawText(rule.amountMinor)
        accountId = rule.accountId
        categoryId = rule.categoryId
        frequency = rule.frequency
        startDate = rule.startDate
        autoCreate = rule.autoCreate
        note = rule.note ?? ""
    }

    private func save() {
        guard let accountId, let amount = Money.parse(amountText), amount > 0 else { return }
        let trimmed = title.trimmingCharacters(in: .whitespaces)

        if let rule {
            let scheduleChanged = rule.startDate != startDate || rule.frequency != frequency
            rule.title = trimmed
            rule.templateType = type
            rule.amountMinor = amount
            rule.accountId = accountId
            rule.categoryId = categoryId
            rule.frequency = frequency
            rule.startDate = startDate
            if scheduleChanged {
                // 修改开始日或频率后从新的起点计算，避免沿用旧 nextDate 意外补记历史流水。
                rule.nextDate = startDate
            }
            rule.autoCreate = autoCreate
            rule.note = note.isEmpty ? nil : note
            rule.updatedAt = Date()
        } else {
            guard let bookId = targetBookId else { return }
            let created = RecurringRule(
                bookId: bookId,
                title: trimmed,
                templateType: type,
                amountMinor: amount,
                accountId: accountId,
                frequency: frequency,
                startDate: startDate
            )
            created.categoryId = categoryId
            created.autoCreate = autoCreate
            created.note = note.isEmpty ? nil : note
            context.insert(created)
        }

        PersistenceGuard.save(context, "周期记账")
        // 周期规则变了，提醒跟着重排，不然会按旧日期一直提醒。
        NotificationService.reschedule(context: context)
        Haptics.success()
        dismiss()
    }
}
