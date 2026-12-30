import SwiftUI
import SwiftData

/// 常用组合管理：增删改；「记一笔」里也能直接存。
struct QuickTemplateListView: View {
    @Environment(\.modelContext) private var context
    @Query private var templates: [QuickTemplate]
    @Query private var accounts: [Account]
    @Query private var categories: [Category]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var editing: QuickTemplate?
    @State private var showAdd = false
    @State private var deleteTarget: QuickTemplate?
    @State private var showDeleteConfirm = false

    private var live: [QuickTemplate] {
        templates
            .filter { $0.deletedAt == nil && BookScope.matches($0.bookId, raw: currentBookRaw) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    var body: some View {
        List {
            Section {
                if live.isEmpty {
                    Text("还没有常用组合。\n在「记一笔」里填好金额和分类后，点右上角「···」→ 保存为常用组合。")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                ForEach(live, id: \.id) { template in
                    Button {
                        editing = template
                    } label: {
                        row(template)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            deleteTarget = template
                            showDeleteConfirm = true
                        } label: {
                            Text("删除")
                        }
                    }
                }
            } footer: {
                Text("点一下编辑，左滑删除。记一笔时点模板即可一键套用。")
            }
        }
        .ledgerTabBarClearance()
        .scrollContentBackground(.hidden)
        .background(Theme.pageBackground)
        .confirmationDialog(
            "删除这个常用组合？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) { confirmDelete() }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("删除后记一笔时不能再一键套用；已记的流水不受影响。")
        }
        .navigationTitle("常用组合")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAdd = true
                } label: {
                    Image(systemName: "plus").toolbarCapsuleLabel()
                }
                .accessibilityLabel("新建常用组合")
                .accessibilityIdentifier("quickTemplates.add")
            }
        }
        .sheet(item: $editing) { template in
            QuickTemplateEditView(template: template)
        }
        .sheet(isPresented: $showAdd) {
            QuickTemplateEditView(template: nil)
        }
    }

    private func confirmDelete() {
        guard let template = deleteTarget else { return }
        deleteTarget = nil
        template.deletedAt = Date()
        template.updatedAt = Date()
        guard PersistenceGuard.save(context, "常用组合") else { return }
        Haptics.warning()
        UndoCenter.shared.offer(message: "已删除常用组合") {
            template.deletedAt = nil
            template.updatedAt = Date()
            PersistenceGuard.save(context, "撤销删除常用组合")
        }
    }

    private func row(_ template: QuickTemplate) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(template.name)
                    .font(.subheadline)
                Spacer()
                if let amount = template.amountMinor, amount > 0 {
                    Text(Money.format(amount))
                        .font(Theme.Fonts.amountM)
                        .monospacedDigit()
                }
            }
            Text(detailLine(template))
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }

    private func detailLine(_ template: QuickTemplate) -> String {
        var parts: [String] = [template.type.displayName]
        if let categoryId = template.categoryId,
           let category = categories.first(where: { $0.id == categoryId }) {
            parts.append(category.name)
        }
        if let accountId = template.accountId,
           let account = accounts.first(where: { $0.id == accountId }) {
            parts.append(account.displayName)
        }
        if let payee = template.payee, !payee.isEmpty { parts.append(payee) }
        if let note = template.note, !note.isEmpty { parts.append(note) }
        return parts.joined(separator: " · ")
    }
}

/// 新建 / 编辑常用组合
struct QuickTemplateEditView: View {
    let template: QuickTemplate?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var books: [Book]
    @Query private var accounts: [Account]
    @Query private var categories: [Category]

    @State private var name = ""
    @State private var type: TxnType = .expense
    @State private var amountText = ""
    @State private var accountId: UUID?
    @State private var categoryId: UUID?
    @State private var payee = ""
    @State private var note = ""

    init(template: QuickTemplate?) {
        self.template = template
        _name = State(initialValue: template?.name ?? "")
        _type = State(initialValue: template?.type ?? .expense)
        _amountText = State(initialValue: template?.amountMinor.map { Money.rawText($0) } ?? "")
        _accountId = State(initialValue: template?.accountId)
        _categoryId = State(initialValue: template?.categoryId)
        _payee = State(initialValue: template?.payee ?? "")
        _note = State(initialValue: template?.note ?? "")
    }

    private var targetBookId: UUID? {
        template?.bookId ?? BookScope.currentId ?? books.first?.id
    }

    private var activeAccounts: [Account] {
        accounts
            .filter {
                $0.deletedAt == nil && !$0.isArchived && !$0.isSystem
                    && ($0.bookId == targetBookId)
            }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var selectableCategories: [Category] {
        let kind: CategoryKind = type == .income ? .income : .expense
        return categories
            .filter {
                $0.deletedAt == nil && !$0.isArchived && $0.kind == kind
                    && ($0.bookId == targetBookId)
            }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var canSave: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if amountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return (Money.parse(amountText) ?? 0) > 0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("名称") {
                    TextField("如 星巴克拿铁", text: $name)
                }

                Section("内容") {
                    Picker("类型", selection: $type) {
                        Text("支出").tag(TxnType.expense)
                        Text("收入").tag(TxnType.income)
                        Text("转账").tag(TxnType.transfer)
                    }
                    TextField("金额（可选，元）", text: $amountText)
                        .keyboardType(.decimalPad)
                    Picker("账户", selection: $accountId) {
                        Text("不指定").tag(UUID?.none)
                        ForEach(activeAccounts, id: \.id) { account in
                            Text(account.displayName).tag(UUID?.some(account.id))
                        }
                    }
                    if type != .transfer {
                        NavigationLink {
                            CategorySelectionList(
                                title: "选择分类",
                                categories: selectableCategories,
                                selection: $categoryId,
                                noneTitle: "不指定"
                            )
                        } label: {
                            HStack(spacing: Theme.Spacing.s) {
                                Text("分类")
                                    .foregroundStyle(.primary)
                                Spacer(minLength: Theme.Spacing.s)
                                if let selected = selectableCategories.first(where: { $0.id == categoryId }) {
                                    CategoryIconView(category: selected, size: 24)
                                    Text(selected.name)
                                        .foregroundStyle(Theme.textSecondary)
                                        .lineLimit(1)
                                } else {
                                    Text("不指定")
                                        .foregroundStyle(Theme.textSecondary)
                                }
                            }
                        }
                    }
                }

                Section("其它（可选）") {
                    TextField("商家 / 对方", text: $payee)
                    TextField("备注", text: $note)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .onAppear { categoryId = normalizedCategoryId() }
            .onChange(of: type) { _, newValue in
                categoryId = normalizedCategoryId(for: newValue)
            }
            .navigationTitle(template == nil ? "新建常用组合" : "编辑常用组合")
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
        }
    }

    /// 当前 state 中仍可用的分类；无效引用（归档/删除/跨类型/跨账本/转账）归为 nil。
    private func normalizedCategoryId(for type: TxnType? = nil) -> UUID? {
        QuickTemplateService.validCategoryId(
            categoryId,
            type: type ?? self.type,
            categories: categories,
            bookId: targetBookId
        )
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let savedCategoryId = normalizedCategoryId()
        let amount = Money.parse(amountText)
        let validAmount: Int64? = {
            guard let amount, amount > 0 else { return nil }
            return amount
        }()

        if let template {
            template.name = trimmedName
            template.type = type
            template.amountMinor = validAmount
            template.accountId = accountId
            template.categoryId = savedCategoryId
            template.payee = payee.isEmpty ? nil : payee
            template.note = note.isEmpty ? nil : note
            template.updatedAt = Date()
        } else {
            let nextOrder = (try? context.fetch(FetchDescriptor<QuickTemplate>()).map { $0.sortOrder }.max()) ?? nil
            let created = QuickTemplate(
                bookId: BookScope.currentId ?? books.first?.id ?? UUID(),
                name: trimmedName,
                type: type,
                amountMinor: validAmount,
                accountId: accountId,
                categoryId: savedCategoryId,
                payee: payee.isEmpty ? nil : payee,
                note: note.isEmpty ? nil : note,
                sortOrder: (nextOrder ?? 0) + 1
            )
            context.insert(created)
        }

        PersistenceGuard.save(context, "常用组合")
        Haptics.success()
        dismiss()
    }
}
