import SwiftUI

/// 预览单行明细编辑结果（纯值类型，回传给 `ImportPreviewStepView` 更新预览行）。
struct ImportItemEditResult {
    var amountMinor: Int64
    var kind: CategoryKind
    var categoryId: UUID?
    var accountId: UUID?
    var occurredAt: Date
    var note: String
    var isSkipped: Bool
    var isTransfer: Bool
}

/// 导入解析预览「点条目编辑明细」弹窗：金额、收支方向/互转、分类、账户、时间、备注、本次跳过。
struct ImportItemEditSheet: View {
    @Environment(\.dismiss) private var dismiss

    let item: ImportPreviewItem
    let accounts: [Account]
    let categories: [Category]
    let onSave: (ImportItemEditResult) -> Void

    @State private var amountText: String
    @State private var selectedKind: CategoryKind
    @State private var treatAsTransfer: Bool
    @State private var pickedCategoryId: UUID?
    @State private var pickedAccountId: UUID?
    @State private var occurredAt: Date
    @State private var note: String
    @State private var skipThis: Bool

    init(
        item: ImportPreviewItem,
        accounts: [Account],
        categories: [Category],
        onSave: @escaping (ImportItemEditResult) -> Void
    ) {
        self.item = item
        self.accounts = accounts
        self.categories = categories
        self.onSave = onSave

        let initialKind = item.row.kind ?? item.suggestedKind ?? .expense
        _amountText = State(initialValue: Money.rawText(Money.absMinor(item.row.amountMinor)))
        _selectedKind = State(initialValue: initialKind)
        _treatAsTransfer = State(initialValue: item.isTransferLike)
        _occurredAt = State(initialValue: item.row.occurredAt)
        _note = State(initialValue: item.row.note ?? "")
        _skipThis = State(initialValue: item.isSkipped)
        _pickedAccountId = State(initialValue: item.accountIdOverride ?? item.row.accountIdOverride)

        // 初始分类必须是 store 中真实存在且与当前收支方向一致的分类；绝不跨方向错配。
        let activeCats = categories.filter { $0.deletedAt == nil && !$0.isArchived }
        let matched: Category? = {
            if let cid = item.predictedCategoryId,
               let hit = activeCats.first(where: { $0.id == cid && $0.kind == initialKind }) {
                return hit
            }
            return activeCats.first { $0.name == item.predictedCategoryName && $0.kind == initialKind }
        }()
        _pickedCategoryId = State(initialValue: matched?.id)
    }

    private var categoryPool: [Category] {
        categories
            .filter { $0.kind == selectedKind && $0.deletedAt == nil && !$0.isArchived }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var selectedCategoryName: String {
        if let id = pickedCategoryId, let hit = categories.first(where: { $0.id == id }) {
            return hit.name
        }
        return "请选择分类"
    }

    private var parsedAmountMinor: Int64? {
        guard let value = Money.parse(amountText), value > 0 else { return nil }
        return value
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("编辑明细", mode: .sheet) {
                    Button("保存") { commit() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule(enabled: parsedAmountMinor != nil)
                        .disabled(parsedAmountMinor == nil)
                }

                List {
                    Section {
                        HStack {
                            Text("金额")
                                .font(Theme.Fonts.rowTitle)
                            Spacer()
                            TextField("0.00", text: $amountText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .font(Theme.Fonts.amountM)
                                .monospacedDigit()
                                .frame(maxWidth: 180)
                        }
                        if item.isTransferLike {
                            Toggle("记为互转（不计收支）", isOn: $treatAsTransfer)
                                .tint(Theme.accent)
                        }
                        if !treatAsTransfer {
                            HStack {
                                Text("类型")
                                    .font(Theme.Fonts.rowTitle)
                                Spacer()
                                LedgerSegmentedControl(
                                    options: [
                                        LedgerSegmentedOption(value: CategoryKind.expense, title: "支出"),
                                        LedgerSegmentedOption(value: CategoryKind.income, title: "收入")
                                    ],
                                    selection: $selectedKind
                                )
                                .fixedSize(horizontal: true, vertical: false)
                            }
                            NavigationLink {
                                CategorySelectionList(
                                    title: "选择分类",
                                    categories: categoryPool,
                                    selection: $pickedCategoryId,
                                    noneTitle: "未选择（默认归其他）",
                                    headerMode: .push
                                )
                            } label: {
                                HStack {
                                    Text("分类").font(Theme.Fonts.rowTitle)
                                    Spacer()
                                    Text(selectedCategoryName)
                                        .font(Theme.Fonts.footnote)
                                        .foregroundStyle(Theme.textSecondary)
                                }
                            }
                        }
                    }

                    Section {
                        Picker("账户", selection: $pickedAccountId) {
                            Text("默认账户").tag(Optional<UUID>.none)
                            ForEach(accounts, id: \.id) { account in
                                Text(account.displayName).tag(Optional(account.id))
                            }
                        }
                        DatePicker("时间", selection: $occurredAt, displayedComponents: [.date, .hourAndMinute])
                        TextField("备注", text: $note)
                    }

                    if !item.isHardDuplicate {
                        Section {
                            Toggle("本次跳过此条", isOn: $skipThis)
                                .tint(Theme.accent)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: selectedKind) { _, newKind in
                // 切换收支方向时，若原分类不属于新方向，自动换成新方向下的同名分类或默认兜底分类
                if let id = pickedCategoryId, let cur = categories.first(where: { $0.id == id }), cur.kind == newKind {
                    return
                }
                let pool = categories
                    .filter { $0.kind == newKind && $0.deletedAt == nil && !$0.isArchived }
                    .sorted { $0.sortOrder < $1.sortOrder }
                let oldName = categories.first(where: { $0.id == pickedCategoryId })?.name
                pickedCategoryId = pool.first(where: { $0.name == oldName })?.id
                    ?? pool.first(where: { $0.name == (newKind == .income ? "其他收入" : "其他") })?.id
                    ?? pool.first?.id
            }
        }
    }

    private func commit() {
        guard let amount = parsedAmountMinor else { return }
        // 非互转若未指定分类，兜底为该方向「其他」分类，保证写库时分类归属明确
        let resolvedCatId: UUID? = treatAsTransfer ? nil : (pickedCategoryId ?? categoryPool.first(where: {
            $0.name == (selectedKind == .income ? "其他收入" : "其他")
        })?.id ?? categoryPool.first?.id)
        onSave(ImportItemEditResult(
            amountMinor: amount,
            kind: selectedKind,
            categoryId: resolvedCatId,
            accountId: pickedAccountId,
            occurredAt: occurredAt,
            note: note,
            isSkipped: item.isHardDuplicate ? true : skipThis,
            isTransfer: treatAsTransfer
        ))
        dismiss()
    }
}
