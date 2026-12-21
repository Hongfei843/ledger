import SwiftUI
import SwiftData
import PhotosUI
import UIKit

/// 外部（截图识别 / 快捷指令 / 相册）带进来的预填值
struct EntrySheetPrefill {
    var amountMinor: Int64? = nil
    var payee: String? = nil
    var note: String? = nil
    var occurredAt: Date? = nil
    var accountId: UUID? = nil
    var hint: String? = nil
    var detectedBankId: String? = nil
    var detectedBankName: String? = nil
    var detectedCardTail: String? = nil
    var detectedAccountTypeRaw: String? = nil
}

extension EntrySheetPrefill {
    init(draft: ScreenshotImportDraft) {
        let hint: String
        if draft.amountMinor == nil {
            hint = "没识别出金额，请手动输入"
        } else if draft.confidence < 0.6 {
            hint = "截图识别置信度较低，请核对金额"
        } else {
            hint = "已从截图识别，请核对"
        }
        self.init(
            amountMinor: draft.amountMinor,
            payee: draft.payee,
            note: nil,
            occurredAt: nil,
            accountId: nil,
            hint: hint,
            detectedBankId: draft.bankId,
            detectedBankName: draft.bankName,
            detectedCardTail: draft.cardTail,
            detectedAccountTypeRaw: draft.paymentAccountTypeRaw
        )
    }
}

struct EntrySheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @Query private var accounts: [Account]
    @Query private var categories: [Category]
    @Query private var books: [Book]
    @Query private var claims: [Claim]
    @Query private var templates: [QuickTemplate]
    @Query private var statements: [Statement]
    @Query private var allTxns: [Txn]

    @State private var amountText = "0"
    /// 分类格统一列宽（常用行与全部网格共用，量到容器宽度后才有值）
    @State private var gridColumnWidth: CGFloat = 0
    /// 每行分类格数：常规 iPhone 5 个、大屏 6 个，由容器宽度决定
    @State private var gridColumns = CategoryGridMetrics.compactColumns
    /// 简易计算器：累积值（分）+ 待执行运算符。金额运算全部走 Int64 且有溢出饱和。
    @State private var accumMinor: Int64?
    @State private var pendingOp: String?
    @State private var expressionHint = ""
    @State private var selectedType: TxnType = .expense
    @State private var selectedCategoryId: UUID?
    @State private var selectedAccountId: UUID?
    @State private var counterAccountId: UUID?
    @State private var note = ""
    /// 当前已选中的二级标签（只存在于本次编辑会话，用来实现「排他」与切分类清理）
    @State private var appliedSubcategory: String?
    @State private var payee = ""
    @State private var occurredAt = Date()
    @State private var isReimbursable = false
    @State private var photoItem: PhotosPickerItem?
    @State private var isRecognizing = false
    @State private var ocrHint: String?
    /// 连续记账：保存后留在当前页，只清金额，分类与账户保持不变。
    @AppStorage("entry.keepGoingAfterSave") private var keepGoingAfterSave = false
    @State private var showSaveTemplate = false
    @State private var templateName = ""
    @State private var saveError: String?
    @State private var showAddAccount = false
    @State private var showAccountPicker = false
    @State private var showCategoryPicker = false
    @State private var accountSearch = ""
    /// 备注/商家/标签/报销默认收成一条紧凑入口，避免它们被挤出首屏；
    /// 编辑已有记录或带了预填内容时默认展开。
    @State private var showExtraFields = false
    @State private var accountUsage: [UUID: Int] = [:]
    @State private var showAddDetectedAccount = false
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    /// 传入已有流水表示编辑模式；onSaved 用于父视图展示保存反馈，
    /// onSavedTxn 把刚保存的流水交给父视图，用来做「撤销刚才这笔」。
    private let editingTxn: Txn?
    private let prefill: EntrySheetPrefill?
    private let onSaved: ((String) -> Void)?
    private let onSavedTxn: ((Txn) -> Void)?

    init(
        editingTxn: Txn? = nil,
        prefill: EntrySheetPrefill? = nil,
        onSaved: ((String) -> Void)? = nil,
        onSavedTxn: ((Txn) -> Void)? = nil
    ) {
        self.editingTxn = editingTxn
        self.prefill = prefill
        self.onSaved = onSaved
        self.onSavedTxn = onSavedTxn

        let initialAmount: String
        if let editingTxn {
            initialAmount = Money.rawText(editingTxn.amountMinor)
        } else if let prefillAmount = prefill?.amountMinor, prefillAmount > 0 {
            initialAmount = Money.rawText(prefillAmount)
        } else {
            initialAmount = "0"
        }

        _amountText = State(initialValue: initialAmount)
        _selectedType = State(initialValue: editingTxn?.type ?? .expense)
        _selectedCategoryId = State(initialValue: editingTxn?.categoryId)
        _selectedAccountId = State(initialValue: editingTxn?.accountId ?? prefill?.accountId)
        _counterAccountId = State(initialValue: editingTxn?.counterAccountId)
        _note = State(initialValue: editingTxn?.note ?? prefill?.note ?? "")
        _payee = State(initialValue: editingTxn?.payee ?? prefill?.payee ?? "")
        _occurredAt = State(initialValue: editingTxn?.occurredAt ?? prefill?.occurredAt ?? Date())
        _isReimbursable = State(initialValue: editingTxn?.isReimbursable ?? false)
        _showExtraFields = State(initialValue: editingTxn != nil
            || !(prefill?.payee ?? "").isEmpty
            || !(prefill?.note ?? "").isEmpty)
        _ocrHint = State(initialValue: editingTxn == nil ? prefill?.hint : nil)
    }

    // MARK: - 顶栏

    /// 自绘顶栏：取消 + 居中标题 + 两个 44pt 线性图标，单层、不带系统玻璃胶囊。
    private var entryHeader: some View {
        ZStack {
            Text(editingTxn == nil ? "记一笔" : "编辑")
                .font(Theme.Fonts.cardTitle)
                .foregroundStyle(.primary)
                .allowsHitTesting(false)

            HStack(spacing: 0) {
                Button {
                    dismiss()
                } label: {
                    Text("取消")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                    ZStack {
                        if isRecognizing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "text.viewfinder")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("从截图识别")

                Menu {
                    Button {
                        templateName = defaultTemplateName()
                        showSaveTemplate = true
                    } label: {
                        Label("保存为常用组合", systemImage: "bolt.badge.plus")
                    }
                    Divider()
                    Toggle(isOn: $keepGoingAfterSave) {
                        Label("连续记账", systemImage: "repeat")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多")
            }
        }
        .frame(height: 48)
        .padding(.horizontal, Theme.Spacing.m)
    }

    // MARK: - 数据

    private var currentBookId: UUID? { UUID(uuidString: currentBookRaw) }
    private func bookMatches(_ id: UUID) -> Bool { BookScope.matches(id, raw: currentBookRaw) }

    private var baseAccounts: [Account] {
        let list = accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && bookMatches($0.bookId)
        }
        return AccountUsageService.orderedAccounts(list, usage: accountUsage)
    }

    private var filteredAccounts: [Account] {
        // 信用卡退款、溢缴款也属于收入，不能因为账户是负债就悄悄换掉原账户。
        baseAccounts
    }

    private var transferTargets: [Account] {
        baseAccounts.filter { $0.id != selectedAccountId }
    }

    /// OCR 识别到的付款方式
    private var detectedPaymentDraft: DetectedPaymentMethod? {
        guard let prefill, let bankName = prefill.detectedBankName, !bankName.isEmpty else { return nil }
        let type = prefill.detectedAccountTypeRaw.flatMap { AccountType(rawValue: $0) } ?? .debit
        return DetectedPaymentMethod(
            bankId: prefill.detectedBankId,
            bankName: bankName,
            accountType: type,
            cardTail: prefill.detectedCardTail
        )
    }

    /// 账户里是否已经有这张卡
    private var detectedMatchedAccount: Account? {
        guard let detected = detectedPaymentDraft else { return nil }
        if let tail = detected.cardTail, !tail.isEmpty {
            if let exact = filteredAccounts.first(where: { $0.cardTail == tail }) {
                return exact
            }
        }
        if let bankId = detected.bankId {
            return filteredAccounts.first { $0.bankId == bankId && $0.type == detected.accountType }
                ?? filteredAccounts.first { $0.bankId == bankId }
        }
        return nil
    }

    /// 每个分类的累计记账笔数。只在出现时算一次，避免每次渲染都扫全表。
    @State private var usageCache: [UUID: Int] = [:]

    private var usageCounts: [UUID: Int] { usageCache }

    private var filteredCategories: [Category] {
        let kind: CategoryKind = selectedType == .income ? .income : .expense
        let counts = usageCounts
        return categories
            .filter {
                $0.deletedAt == nil && !$0.isArchived && $0.kind == kind && bookMatches($0.bookId)
                    // 「转账」是顶部类型切换，不是消费分类；留在分类网格里容易让人误以为转账还要选分类。
                    && $0.name != "转账"
            }
            .sorted { lhs, rhs in
                let left = counts[lhs.id] ?? 0
                let right = counts[rhs.id] ?? 0
                if left != right { return left > right }
                // 兜底项「其他」在同样没被用过时沉底，把常用消费分类让到前面。
                if lhs.name == "其他" { return false }
                if rhs.name == "其他" { return true }
                return lhs.sortOrder < rhs.sortOrder
            }
    }

    private var amountMinor: Int64 {
        Money.parse(amountText) ?? 0
    }

    /// 计入未结算的加减：100 + 20 还没按「=」时，保存应当存 120。
    private var effectiveAmountMinor: Int64 {
        if let acc = accumMinor, let op = pendingOp {
            return applyOperation(op, acc: acc, value: amountMinor)
        }
        return amountMinor
    }

    private var selectedCategory: Category? {
        filteredCategories.first { $0.id == selectedCategoryId }
    }

    private var selectedAccountName: String {
        filteredAccounts.first { $0.id == selectedAccountId }?.name ?? "选择账户"
    }

    private var amountCardSubtitle: String {
        "\(selectedAccountName) · \(DateFormatter.ledgerShort.string(from: occurredAt))"
    }

    /// 账户弹层里按关键词过滤后的结果；空搜索返回全部（仍按使用频率排序）。
    private var pickerAccounts: [Account] {
        AccountUsageService.filterAccounts(filteredAccounts, keyword: accountSearch)
    }

    /// 账户弹层按「资产与现金 / 信用与负债」分组，组内保持使用频率顺序；
    /// 账户多了以后找信用卡、贷款不用在全表里翻。
    private var pickerAccountGroups: [(title: String, accounts: [Account])] {
        AccountUsageService.pickerGroups(pickerAccounts)
    }

    /// 账户选择面板：大高度一次看全，按使用频率排序（最常用的排最前），支持搜索，点一下即选。
    private var accountPickerSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: Theme.Spacing.m) {
                    Text("选择账户")
                        .font(Theme.Fonts.sectionTitle)
                    Spacer()
                    LedgerIconButton(systemName: "xmark", label: "关闭账户选择") {
                        accountSearch = ""
                        showAccountPicker = false
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
                .frame(height: 56)

                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                    TextField("搜索账户", text: $accountSearch)
                        .font(Theme.Fonts.body)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !accountSearch.isEmpty {
                        Button {
                            accountSearch = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.textTertiary)
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空搜索")
                    }
                }
                .padding(.horizontal, Theme.Spacing.m)
                .frame(height: 44)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        .strokeBorder(Theme.divider.opacity(0.8), lineWidth: 0.5)
                )
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.s)

                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        if pickerAccounts.isEmpty {
                            VStack(spacing: Theme.Spacing.s) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(Theme.textTertiary)
                                Text("没有匹配的账户")
                                    .font(Theme.Fonts.footnoteStrong)
                                    .foregroundStyle(.primary)
                                Text("换个关键词，或清空搜索查看全部账户")
                                    .font(Theme.Fonts.small)
                                    .foregroundStyle(Theme.textSecondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, Theme.Spacing.xxl)
                        } else {
                            Text("按使用频率排序，点一下即选")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal, Theme.Spacing.xs)

                            ForEach(Array(pickerAccountGroups.enumerated()), id: \.offset) { _, group in
                                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                    Text(group.title)
                                        .font(Theme.Fonts.smallStrong)
                                        .foregroundStyle(Theme.textSecondary)
                                        .padding(.horizontal, Theme.Spacing.xs)

                                    VStack(spacing: 0) {
                                        ForEach(Array(group.accounts.enumerated()), id: \.element.id) { index, account in
                                            Button {
                                                selectedAccountId = account.id
                                                accountSearch = ""
                                                showAccountPicker = false
                                                Haptics.selection()
                                            } label: {
                                                accountPickerRow(account)
                                            }
                                            .buttonStyle(PressableStyle())
                                            if index < group.accounts.count - 1 {
                                                Divider()
                                                    .padding(.leading, 60)
                                                    .padding(.trailing, Theme.Spacing.m)
                                            }
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                                    .cardStyle()
                                }
                            }
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.xs)
                    .padding(.bottom, Theme.Spacing.xxl + Theme.Spacing.l)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background { Theme.pageBackground.ignoresSafeArea() }
            .toolbar(.hidden, for: .navigationBar)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func accountPickerRow(_ account: Account) -> some View {
        let selected = selectedAccountId == account.id
        return HStack(spacing: Theme.Spacing.m) {
            BankMarkView(
                bankId: account.bankId,
                fallbackEmoji: account.iconEmoji,
                fallbackColorHex: account.colorHex,
                accountType: account.type,
                size: 36
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(account.displayName)
                    .font(selected ? Theme.Fonts.rowTitleStrong : Theme.Fonts.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let sub = account.typeSubtitle {
                    Text(sub)
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Theme.Spacing.s)
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .frame(minHeight: 56)
        .background(selected ? Theme.accentSoft : Color.clear)
        .contentShape(Rectangle())
    }

    /// 分类选择面板：所有分类一格不挤地铺开，选完自动收起；记一笔主界面只展示常用一行，不再出现被截断的半排图标。
    private var categoryPickerSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: Theme.Spacing.m) {
                    Text("选择分类")
                        .font(Theme.Fonts.sectionTitle)
                    Spacer()
                    LedgerIconButton(systemName: "xmark", label: "关闭分类选择") {
                        showCategoryPicker = false
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
                .frame(height: 56)

                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 6)], alignment: .leading, spacing: 10) {
                        ForEach(filteredCategories, id: \.id) { category in
                            categoryCell(category, dismissOnSelect: true)
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.xs)
                    .padding(.bottom, Theme.Spacing.xxl)
                }
            }
            .background { Theme.pageBackground.ignoresSafeArea() }
            .toolbar(.hidden, for: .navigationBar)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var canSave: Bool {
        guard effectiveAmountMinor > 0,
              let accountId = selectedAccountId,
              filteredAccounts.contains(where: { $0.id == accountId }) else { return false }
        if selectedType == .transfer {
            return counterAccountId != nil && counterAccountId != accountId
        }
        // 与 docs30 口径一致：金额 + 分类是支出的必填项；账户已自动带入首个可用账户。
        guard let categoryId = selectedCategoryId,
              filteredCategories.contains(where: { $0.id == categoryId }) else { return false }
        return true
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                entryHeader
                typePicker

                if editingTxn == nil, let detected = detectedPaymentDraft, detectedMatchedAccount == nil {
                    detectedPaymentBanner(detected)
                }

                if filteredAccounts.isEmpty {
                    VStack(spacing: Theme.Spacing.s) {
                        Label("当前账本还没有可用账户", systemImage: "wallet.bifold")
                            .font(.subheadline)
                        Button("先添加账户") { showAddAccount = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Theme.Spacing.xl)
                    Spacer(minLength: 0)
                    bottomBar
                } else {
                    // 上半区整体滚动（金额卡 / 常用账户 / 常用分类 / 日期 / 备注），
                    // 键盘与保存按钮固定底部；不再让分类区被日期条半截切掉。
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                            amountCard
                            if selectedType == .transfer {
                                transferBody
                            } else {
                                accountQuickRow
                                if !activeTemplates.isEmpty { templateStrip }
                                categorySection
                            }
                            quickDateBar
                            inputSection
                        }
                        .padding(.bottom, Theme.Spacing.xs)
                    }
                    .frame(maxHeight: .infinity)
                    .background {
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { updateGridColumnWidth(containerWidth: geo.size.width) }
                                .onChange(of: geo.size.width) { _, width in
                                    updateGridColumnWidth(containerWidth: width)
                                }
                        }
                    }
                    bottomBar
                }
            }
            .background { Theme.pageBackground.ignoresSafeArea() }
            .interactiveDismissDisabled(true)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showAccountPicker) {
                accountPickerSheet
            }
            .sheet(isPresented: $showCategoryPicker) {
                categoryPickerSheet
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task { await recognize(item) }
            }
            .onAppear(perform: prepareDefaults)
            .sheet(isPresented: $showAddDetectedAccount, onDismiss: {
                if let matched = detectedMatchedAccount {
                    selectedAccountId = matched.id
                }
            }) {
                if let detected = detectedPaymentDraft {
                    AccountEditView(
                        account: nil,
                        prefillName: detected.suggestedAccountName,
                        prefillBankId: detected.bankId,
                        prefillCardTail: detected.cardTail ?? "",
                        prefillType: detected.accountType
                    )
                }
            }
            .sheet(isPresented: $showAddAccount, onDismiss: prepareDefaults) {
                AccountEditView(account: nil)
            }
            .alert("保存为常用组合", isPresented: $showSaveTemplate) {
                TextField("名称，如 星巴克拿铁", text: $templateName)
                Button("保存") { saveAsTemplate() }
                Button("取消", role: .cancel) { templateName = "" }
            } message: {
                Text("会记住当前类型、金额、账户、分类、商家和备注，下次一键套用。")
            }
            .alert("保存失败", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text(saveError ?? "请稍后重试。")
            }
            .task {
                // 统计频次放到渲染之后，避免打开面板时卡顿。
                // 余额 map 在记账页用不到，不再随打开面板一起全量扫描。
                var counts: [UUID: Int] = [:]
                for txn in allTxns where txn.deletedAt == nil {
                    guard let categoryId = txn.categoryId else { continue }
                    counts[categoryId, default: 0] += 1
                }
                usageCache = counts
                accountUsage = AccountUsageService.usageCounts(txns: allTxns)
            }
        }
    }

    private func typeTitle(_ type: TxnType) -> String {
        type.displayName
    }

    private func selectType(_ type: TxnType) {
        guard selectedType != type else { return }
        Haptics.selection()
        selectedType = type
    }

    /// 自绘三段切换：与统计页口径切换共用同一套「浅底 + 选中卡片」语言，
    /// 不用系统 segmented 的灰底，深色下更干净。
    private var typePicker: some View {
        HStack(spacing: 2) {
            ForEach([TxnType.expense, .income, .transfer], id: \.self) { type in
                let selected = selectedType == type
                Button {
                    selectType(type)
                } label: {
                    Text(typeTitle(type))
                        .font(.system(size: 14, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Theme.cardBackground)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.xs)
        .padding(.bottom, Theme.Spacing.xs)
        .onChange(of: selectedType) { _, _ in
            // 只在当前分类不适用新类型时才重置，套用「常用组合」时不会被覆盖
            if !filteredCategories.contains(where: { $0.id == selectedCategoryId }) {
                selectedCategoryId = filteredCategories.first?.id
            }
            if let current = selectedAccountId,
               !filteredAccounts.contains(where: { $0.id == current }) {
                selectedAccountId = filteredAccounts.first?.id
            }
            if selectedType == .transfer {
                if counterAccountId == nil || counterAccountId == selectedAccountId {
                    counterAccountId = transferTargets.first?.id
                }
            }
            // 注意：不要在这里重置 isReimbursable。
            // 用户可能只是去看一眼收入分类再切回来，勾选状态应该保留。
        }
        .onChange(of: selectedCategoryId) { _, _ in
            // 换了一级分类，旧二级标签就不属于这一类了，直接摘掉；
            // 否则会出现「外卖 · 水费」这种两个分类串在一起的名字。
            if let previous = appliedSubcategory {
                note = Self.removingSubcategory(previous, from: note)
                appliedSubcategory = nil
            }
        }
    }

    /// 金额卡：分类 + 可选账户 + 大金额同卡，账户点开就是完整列表，不再有横滑条。
    private var amountCard: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.m) {
            if selectedType == .transfer {
                LedgerIconBadge(systemImage: "arrow.left.arrow.right", size: 44)
            } else {
                CategoryIconView(category: selectedCategory, size: 44)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(selectedType == .transfer ? "转账" : (selectedCategory?.name ?? "选择分类"))
                    .font(Theme.Fonts.cardTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if selectedType == .transfer {
                    Text(amountCardSubtitle)
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                } else {
                    Text(selectedAccountName)
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: Theme.Spacing.s)

            VStack(alignment: .trailing, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(Money.symbol)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                    Text(amountText)
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .contentTransition(.numericText())
                }
                if !expressionHint.isEmpty {
                    Text(expressionHint)
                        .font(Theme.Fonts.micro)
                        .foregroundStyle(Theme.accent)
                        .monospacedDigit()
                } else if let ocrHint {
                    Label(ocrHint, systemImage: "sparkles")
                        .font(Theme.Fonts.micro)
                        .foregroundStyle(Theme.warning)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.m)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.divider.opacity(0.8), lineWidth: 0.5)
        )
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.s)
        .contentTransition(.numericText())
    }

    private func detectedPaymentBanner(_ detected: DetectedPaymentMethod) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "creditcard")
                .foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text("识别到付款方式：\(detected.displayName)")
                    .font(.caption)
                Text("账户里还没有这张卡，先添加账户或选择其他账户")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("添加") {
                showAddDetectedAccount = true
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Theme.accentSoft, in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.bottom, Theme.Spacing.xs)
    }

    /// 常用账户快捷条：最常用的 3 个直接露出，点一下切账户；
    /// 其余账户收进末尾「更多」打开的完整列表（按使用频率排序），当前账户不在前 3 时会自动替换末位露出。
    private var quickAccounts: [Account] {
        let all = filteredAccounts
        // 3 个常驻 + 末尾「更多」，440pt 宽的 Pro Max 上正好一行放得下，不出现被切掉半截的胶囊。
        let limit = 3
        var top = Array(all.prefix(limit))
        if let selected = selectedAccountId,
           let current = all.first(where: { $0.id == selected }),
           !top.contains(where: { $0.id == selected }) {
            if top.count >= limit { top.removeLast() }
            top.append(current)
        }
        return top
    }

    private var accountQuickRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(quickAccounts, id: \.id) { account in
                    accountQuickChip(account)
                }
                if filteredAccounts.count > quickAccounts.count {
                    Button {
                        Haptics.selection()
                        accountSearch = ""
                        showAccountPicker = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 14, weight: .medium))
                            Text("更多")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(Theme.cardBackground, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.divider, lineWidth: 0.6))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("更多账户")
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, 2)
        }
    }

    private func accountQuickChip(_ account: Account) -> some View {
        let selected = selectedAccountId == account.id
        return Button {
            selectedAccountId = account.id
            Haptics.selection()
        } label: {
            HStack(spacing: 6) {
                BankMarkView(
                    bankId: account.bankId,
                    fallbackEmoji: account.iconEmoji,
                    fallbackColorHex: account.colorHex,
                    accountType: account.type,
                    size: 20
                )
                Text(account.displayName)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .frame(height: 38)
            .background(selected ? Theme.accentSolid : Theme.cardBackground, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(selected ? Color.clear : Theme.divider, lineWidth: 0.6)
            )
            .foregroundStyle(selected ? Color.white : Color.primary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("选择账户 \(account.displayName)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 分类区：主界面只露「常用」一整行 + 一个「全部分类」入口，避免在日期条上方出现被截断的半排图标；
    /// 所有分类在弹层里完整铺开，空间充足、点击目标不打折。
    private var categorySection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            if !frequentCategories.isEmpty {
                sectionTitle("常用")
                    .padding(.horizontal, Theme.Spacing.l)
                categoryGridContent(frequentCategories)
                    .padding(.horizontal, Theme.Spacing.l)
            }
            if filteredCategories.count > frequentCategories.count {
                Button {
                    Haptics.selection()
                    showCategoryPicker = true
                } label: {
                    HStack(spacing: Theme.Spacing.m) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("全部分类")
                                .font(Theme.Fonts.bodyStrong)
                                .foregroundStyle(.primary)
                            Text("共 \(filteredCategories.count) 个 · 当前 \(selectedCategory?.name ?? "未选择")")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: Theme.Spacing.s)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.horizontal, Theme.Spacing.m)
                    .frame(minHeight: 44)
                    .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            .strokeBorder(Theme.divider.opacity(0.8), lineWidth: 0.5)
                    )
                    .padding(.horizontal, Theme.Spacing.l)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("全部分类，当前 \(selectedCategory?.name ?? "未选择")")
            }
        }
    }

    /// 列宽与列数都由容器宽度算出来：常用行与全部网格共用同一套参数
    private func updateGridColumnWidth(containerWidth: CGFloat) {
        let columns = CategoryGridMetrics.columns(for: containerWidth)
        if columns != gridColumns { gridColumns = columns }
        guard let width = CategoryGridMetrics.columnWidth(
            containerWidth: containerWidth,
            horizontalInset: Theme.Spacing.l,
            spacing: Theme.Spacing.xs,
            columns: columns
        ) else { return }
        guard abs(width - gridColumnWidth) > 0.5 else { return }
        gridColumnWidth = width
    }
    private var categoryColumns: [GridItem] {
        // 首帧还没量到宽度时先退回弹性列，避免 0 宽把网格压扁
        guard gridColumnWidth > 1 else {
            return Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.xs), count: gridColumns)
        }
        return Array(repeating: GridItem(.fixed(gridColumnWidth), spacing: Theme.Spacing.xs), count: gridColumns)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.sectionLabel)
            .foregroundStyle(Theme.textSecondary)
    }

    private func categoryGridContent(_ items: [Category]) -> some View {
        LazyVGrid(columns: categoryColumns, alignment: .leading, spacing: 6) {
            ForEach(items, id: \.id) { category in
                categoryCell(category)
            }
        }
    }

    /// 常用：按历史使用频次取前 N 个（N = 每行格数，正好一行放满）；都没用过就取默认前 N 个
    private var frequentCategories: [Category] {
        let counts = usageCounts
        let used = filteredCategories
            .filter { (counts[$0.id] ?? 0) > 0 }
            .sorted { (counts[$0.id] ?? 0) > (counts[$1.id] ?? 0) }
        let top = Array(used.prefix(gridColumns))
        if !top.isEmpty { return top }
        let fallback = filteredCategories.filter { $0.name != "其他" }
        return Array((fallback.isEmpty ? filteredCategories : fallback).prefix(gridColumns))
    }

    private func categoryCell(_ category: Category, dismissOnSelect: Bool = false) -> some View {
        let selected = selectedCategoryId == category.id
        return Button {
            selectedCategoryId = category.id
            Haptics.selection()
            if dismissOnSelect { showCategoryPicker = false }
        } label: {
            VStack(spacing: 5) {
                CategoryIconView(category: category, size: 42)
                    .overlay(
                        RoundedRectangle(cornerRadius: 42 * 0.32, style: .continuous)
                            .strokeBorder(selected ? Theme.accent : Color.clear, lineWidth: 2)
                    )
                Text(category.name)
                    .font(selected ? Theme.Fonts.smallStrong : Theme.Fonts.small)
                    .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 66)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var transferBody: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            accountGroup(title: "转出账户", accounts: filteredAccounts, selection: $selectedAccountId)
            accountGroup(title: "转入账户", accounts: transferTargets, selection: $counterAccountId)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.m)
    }

    private func accountGroup(title: String, accounts list: [Account], selection: Binding<UUID?>) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(title)
                .font(Theme.Fonts.footnote)
                .foregroundStyle(Theme.textSecondary)
            ChipFlowLayout(spacing: Theme.Spacing.s, lineSpacing: Theme.Spacing.xs) {
                ForEach(list, id: \.id) { account in
                    accountChip(account, selection: selection)
                }
            }
        }
    }

    /// 账户 chip：转账页沿用，普通记账的账户已改到金额卡内点开完整列表选择。
    private func accountChip(_ account: Account, selection: Binding<UUID?>) -> some View {
        let selected = selection.wrappedValue == account.id
        return Button {
            selection.wrappedValue = account.id
            Haptics.selection()
        } label: {
            HStack(spacing: 6) {
                BankMarkView(
                    bankId: account.bankId,
                    fallbackEmoji: account.iconEmoji,
                    fallbackColorHex: account.colorHex,
                    accountType: account.type,
                    size: 18
                )
                Text(account.displayName)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                if account.type.isLiability {
                    Text("负债")
                        .font(Theme.Fonts.micro)
                        .foregroundStyle(selected ? .white.opacity(0.78) : Theme.textSecondary)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(selected ? Theme.accentSolid : Theme.cardBackground, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(selected ? Color.clear : Theme.divider, lineWidth: 0.6)
            )
            .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(PressableStyle())
    }

    /// 快捷日期独占一行；日期选择器留在右侧，随时可改具体某天。
    private var quickDateBar: some View {
        HStack(spacing: Theme.Spacing.s) {
            quickDateChip("今天", daysAgo: 0)
            quickDateChip("昨天", daysAgo: 1)
            quickDateChip("前天", daysAgo: 2)
            Spacer(minLength: 0)
            DatePicker("日期", selection: $occurredAt, in: ...Date(), displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.compact)
                .frame(minHeight: 44)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.xs)
    }

    /// 商家 / 备注 / 报销挤在一行；转账没有「对方」，只留备注。
    /// 三个控件高度统一按 32pt（报销是不可输入按钮，但矮一截会显得没对齐）。
    /// 二级细分类：一级不建父子分类，这里只把「二级名」写进备注前缀，
    /// 既保留层次感（早餐/午餐/咖啡奶茶……），又不改动统计口径与数据结构。
    private var subcategoryOptions: [String] {
        guard selectedType == .expense, let name = selectedCategory?.name else { return [] }
        return SeedData.subcategoryHints[name]?.map(\.name) ?? []
    }

    /// 当前备注里挂着的二级标签（只认当前一级分类下的），用来给标签按钮上色。
    private var selectedSubcategoryHint: String? {
        guard let name = selectedCategory?.name,
              let options = SeedData.subcategoryHints[name] else { return nil }
        return options.map(\.name).first { note == $0 || note.hasPrefix($0 + " · ") }
    }

    /// 次要字段区：默认一条 44pt 紧凑入口（首屏可见），点一下展开商家/备注/细分类/报销。
    /// 直接把 4 个输入框摊开会把日期条顶出首屏（1.0.502 复审 P1-01 回归），收成入口后
    /// 核心路径仍是「金额 → 分类 → 日期 → 保存」，需要细节时再展开。
    private var inputSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showExtraFields.toggle()
                }
                Haptics.selection()
            } label: {
                HStack(spacing: Theme.Spacing.s) {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(showExtraFields ? Theme.accent : Theme.textSecondary)
                    Text(extraFieldsSummary)
                        .font(Theme.Fonts.footnote)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if isReimbursable {
                        Text("可报销")
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.accentSoft, in: Capsule())
                            .foregroundStyle(Theme.accent)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: showExtraFields ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        .strokeBorder(Theme.divider, lineWidth: 0.5)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(showExtraFields ? "收起备注、商家、标签、报销" : "展开备注、商家、标签、报销")

            if showExtraFields {
                inputRow
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
    }

    private var extraFieldsSummary: String {
        EntryFormSummary.text(payee: payee, note: note, subcategory: selectedSubcategoryHint)
    }

    private var inputRow: some View {
        // 四个控件挤一行时把水平留白收一点：商家/备注还留得住两三个字，
        // 右边的「细分类」与「报销」也不会把备注压成一条缝。
        HStack(spacing: 8) {
            if selectedType != .transfer {
                TextField("商家 / 对方", text: $payee)
                    .font(Theme.Fonts.callout)
                    .padding(.horizontal, 10)
                    .frame(height: 44)
                    .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous)
                            .strokeBorder(Theme.divider, lineWidth: 0.5)
                    }
            }

            TextField("备注", text: $note)
                .font(Theme.Fonts.callout)
                .padding(.horizontal, 10)
                .frame(height: 44)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous)
                        .strokeBorder(Theme.divider, lineWidth: 0.5)
                }

            if !subcategoryOptions.isEmpty {
                Menu {
                    ForEach(subcategoryOptions, id: \.self) { option in
                        Button(option) { applySubcategory(option) }
                    }
                } label: {
                    Image(systemName: "tag")
                        .font(.caption)
                        .frame(width: 44, height: 44)
                        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous)
                                .strokeBorder(Theme.divider, lineWidth: 0.5)
                        }
                        .foregroundStyle(selectedSubcategoryHint == nil ? Color.secondary : Theme.accent)
                }
                .accessibilityLabel("选择细分类")
            }

            if selectedType == .expense {
                Button {
                    isReimbursable.toggle()
                    Haptics.selection()
                } label: {
                    Text("报销")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 9)
                        .frame(height: 44)
                        .background(
                            isReimbursable ? Theme.accentSoft : Theme.cardBackground,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous)
                                .strokeBorder(isReimbursable ? Theme.accent.opacity(0.45) : Theme.divider, lineWidth: 0.5)
                        }
                        .foregroundStyle(isReimbursable ? Theme.accent : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("可报销")
            }
        }
    }

    /// 二级细分类是「单选」：再点一次取消，选别的就替换。
    ///
    /// 以前是纯前缀追加，连点几次会叠出「外卖 · 水费 · 午餐」这种互相矛盾的组合；
    /// 现在先剥掉已有二级前缀（旧版本可能叠过好几层），再按「同一个 = 取消、不同 = 替换」处理。
    private func applySubcategory(_ name: String) {
        Haptics.selection()
        let wasSelected = appliedSubcategory == name
        note = Self.applyingSubcategory(name, to: note, previous: appliedSubcategory)
        appliedSubcategory = wasSelected ? nil : name
    }

    static func applyingSubcategory(_ next: String, to raw: String, previous: String?) -> String {
        // 优先按「本次会话选过的标签」摘：上一版只按名字表摘，
        // 名字表里没有的（比如从旧数据带过来的）就摘不掉，会一路叠上去。
        var text = raw
        if let previous {
            // 备注里正好只剩这个标签本身时，剥掉就是空字符串。
            text = text == previous ? "" : removingSubcategory(previous, from: text)
        } else {
            text = removingKnownSubcategoryPrefixes(from: text)
        }
        if previous == next { return text }
        return text.isEmpty ? next : "\(next) · \(text)"
    }

    static func removingSubcategory(_ name: String, from raw: String) -> String {
        let prefix = name + " · "
        return raw.hasPrefix(prefix) ? String(raw.dropFirst(prefix.count)) : raw
    }

    static func removingKnownSubcategoryPrefixes(from raw: String) -> String {
        let names = Set(SeedData.subcategoryHints.values.flatMap { $0.map(\.name) })
        var text = raw
        while let separator = text.range(of: " · "),
              names.contains(String(text[text.startIndex..<separator.lowerBound])) {
            text = String(text[separator.upperBound...])
        }
        return text
    }
    /// 快捷日期：今天 / 昨天 / 前天
    private func quickDateChip(_ title: String, daysAgo: Int) -> some View {
        let target = quickDate(daysAgo)
        let selected = AppCalendar.isSameDay(occurredAt, target)
        return Button {
            occurredAt = target
            Haptics.selection()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(selected ? Theme.accentSolid : Theme.cardBackground, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(selected ? Color.clear : Theme.divider, lineWidth: 0.6)
                }
                .foregroundStyle(selected ? .white : Color.primary.opacity(0.72))
        }
        .buttonStyle(.plain)
    }

    private func quickDate(_ daysAgo: Int) -> Date {
        AppCalendar.gregorian.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
    }

    private var bottomBar: some View {
        VStack(spacing: Theme.Spacing.s) {
            EntryKeypad(
                onDigit: { appendKey($0) },
                onDot: { appendKey(".") },
                onBackspace: { appendKey("⌫") },
                onClear: { appendKey("C") },
                onOperator: { pushOperator($0) },
                onEquals: { resolveTotal() }
            )
            Button(action: save) {
                Text(canSave ? "保存 \(Money.format(effectiveAmountMinor))" : "输入金额后保存")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 50)
                    .background(canSave ? Theme.accentSolid : Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .foregroundStyle(canSave ? .white : .secondary)
            }
            .buttonStyle(PressableStyle())
            .disabled(!canSave)
            .padding(.horizontal, Theme.Spacing.l)
        }
        .padding(.top, Theme.Spacing.xs)
        .padding(.bottom, Theme.Spacing.l)
        // 键盘区只铺页面底色，不再画顶部分隔线：
        // 那条 0.5pt 的线紧贴备注栏，看着像输入框被切断（1.0.301 用户反馈）。
        .background(Theme.pageBackground.ignoresSafeArea(edges: .bottom))
    }

    // MARK: - 常用组合

    private var activeTemplates: [QuickTemplate] {
        templates
            .filter { $0.deletedAt == nil && bookMatches($0.bookId) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var templateStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.s) {
                ForEach(activeTemplates, id: \.id) { template in
                    Button {
                        applyTemplate(template)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text(template.name)
                                .font(Theme.Fonts.small)
                                .lineLimit(1)
                            if let amount = template.amountMinor, amount > 0 {
                                Text(Money.format(amount))
                                    .font(Theme.Fonts.smallStrong)
                                    .monospacedDigit()
                            }
                        }
                        .padding(.horizontal, Theme.Spacing.m)
                        .padding(.vertical, 6)
                        .background(Theme.accentSoft, in: Capsule())
                        .foregroundStyle(Theme.accent)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
        }
        .padding(.top, Theme.Spacing.xs)
    }

    private func applyTemplate(_ template: QuickTemplate) {
        guard let selection = QuickTemplateService.selection(from: template, accounts: accounts, categories: categories) else { return }

        selectedType = selection.type
        if let amount = selection.amountMinor {
            amountText = Money.rawText(amount)
        }
        if let accountId = selection.accountId,
           filteredAccounts.contains(where: { $0.id == accountId }) {
            selectedAccountId = accountId
        }
        if selection.type == .transfer {
            if counterAccountId == nil || counterAccountId == selectedAccountId {
                counterAccountId = transferTargets.first?.id
            }
        } else if let categoryId = selection.categoryId,
                  filteredCategories.contains(where: { $0.id == categoryId }) {
            selectedCategoryId = categoryId
        }
        payee = selection.payee ?? ""
        note = selection.note ?? ""
        if !payee.isEmpty || !note.isEmpty { showExtraFields = true }
        Haptics.selection()
    }

    private func defaultTemplateName() -> String {
        var parts: [String] = []
        if let category = filteredCategories.first(where: { $0.id == selectedCategoryId }) {
            parts.append(category.name)
        } else if selectedType == .transfer {
            parts.append("转账")
        }
        if !payee.isEmpty { parts.append(payee) }
        if parts.isEmpty, let account = filteredAccounts.first(where: { $0.id == selectedAccountId }) {
            parts.append(account.name)
        }
        return parts.isEmpty ? "常用组合" : parts.joined(separator: " · ")
    }

    private func saveAsTemplate() {
        let trimmed = templateName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? defaultTemplateName() : trimmed
        let nextOrder = ((templates.map { $0.sortOrder }.max()) ?? 0) + 1
        let template = QuickTemplate(
            bookId: currentBookId ?? books.first?.id ?? UUID(),
            name: name,
            type: selectedType,
            amountMinor: amountMinor > 0 ? amountMinor : nil,
            accountId: selectedAccountId,
            categoryId: selectedType == .transfer ? nil : selectedCategoryId,
            payee: payee.isEmpty ? nil : payee,
            note: note.isEmpty ? nil : note,
            sortOrder: nextOrder
        )
        context.insert(template)
        PersistenceGuard.save(context, "保存记账改动")
        Haptics.success()
        templateName = ""
    }

    // MARK: - 逻辑

    private func prepareDefaults() {
        if selectedAccountId == nil, let detected = detectedMatchedAccount {
            selectedAccountId = detected.id
        }
        if selectedAccountId == nil {
            // 优先复用上次用的账户，其次第一个
            if let raw = UserDefaults.standard.string(forKey: Self.lastAccountKey),
               let lastId = UUID(uuidString: raw),
               filteredAccounts.contains(where: { $0.id == lastId }) {
                selectedAccountId = lastId
            } else {
                selectedAccountId = filteredAccounts.first?.id
            }
        }
        if let current = selectedAccountId, !filteredAccounts.contains(where: { $0.id == current }) {
            selectedAccountId = filteredAccounts.first?.id
        }
        if selectedCategoryId == nil && selectedType != .transfer {
            // 优先复用上次记账用过的分类
            if let raw = UserDefaults.standard.string(forKey: Self.lastCategoryKey),
               let lastId = UUID(uuidString: raw),
               filteredCategories.contains(where: { $0.id == lastId }) {
                selectedCategoryId = lastId
            } else {
                selectedCategoryId = filteredCategories.first?.id
            }
        }
        if selectedType == .transfer && counterAccountId == nil {
            counterAccountId = transferTargets.first?.id
        }
    }

    private static let lastCategoryKey = "entry.lastCategoryId"
    private static let lastAccountKey = "entry.lastAccountId"

    private func appendKey(_ key: String) {
        if key == "C" {
            amountText = "0"
            accumMinor = nil
            pendingOp = nil
            expressionHint = ""
            Haptics.warning()
            return
        }
        if key == "⌫" {
            amountText = String(amountText.dropLast())
            if amountText.isEmpty { amountText = "0" }
            return
        }
        if key == "." {
            if amountText.contains(".") { return }
            amountText += "."
            return
        }
        if amountText == "0" {
            amountText = key
        } else {
            amountText += key
        }
        Haptics.tap()
    }

    // MARK: - 简易计算器（加减）

    /// 点「+ / −」：先把当前输入并入累积值，再等下一个数字。
    private func pushOperator(_ op: String) {
        let value = amountMinor
        let acc: Int64
        if let existing = accumMinor, let pending = pendingOp {
            acc = applyOperation(pending, acc: existing, value: value)
        } else {
            acc = value
        }
        accumMinor = acc
        pendingOp = op
        amountText = "0"
        expressionHint = "\(Money.format(acc)) \(op == "+" ? "+" : "−")"
        Haptics.tap()
    }

    /// 点「=」：结算成最终金额写回输入框。
    private func resolveTotal() {
        guard let acc = accumMinor, let op = pendingOp else {
            expressionHint = ""
            return
        }
        let total = applyOperation(op, acc: acc, value: amountMinor)
        accumMinor = nil
        pendingOp = nil
        amountText = Money.rawText(total)
        expressionHint = ""
        Haptics.success()
    }

    /// 加减运算：溢出时饱和到 Int64 极值，不做 trap。
    private func applyOperation(_ op: String, acc: Int64, value: Int64) -> Int64 {
        switch op {
        case "+":
            let (sum, overflow) = acc.addingReportingOverflow(value)
            return overflow ? Int64.max : sum
        case "-":
            let (diff, overflow) = acc.subtractingReportingOverflow(value)
            return overflow ? Int64.min : diff
        default:
            return value
        }
    }

    private func save() {
        if pendingOp != nil { resolveTotal() }
        guard canSave, let accountId = selectedAccountId else { return }
        let bookId = currentBookId ?? books.first?.id ?? UUID()
        let previousCreditAccountId = editingTxn?.type == .transfer ? editingTxn?.counterAccountId : nil
        let editSnapshot = editingTxn.map { TxnEditSnapshot(txn: $0) }
        let previousCounterAccountId = editingTxn?.counterAccountId

        let txn: Txn
        if let editingTxn {
            editingTxn.type = selectedType
            editingTxn.amountMinor = effectiveAmountMinor
            editingTxn.accountId = accountId
            editingTxn.counterAccountId = selectedType == .transfer ? counterAccountId : nil
            editingTxn.categoryId = selectedType == .transfer ? nil : selectedCategoryId
            editingTxn.note = note.isEmpty ? nil : note
            editingTxn.payee = payee.isEmpty ? nil : payee
            editingTxn.occurredAt = occurredAt
            applyReimbursable(to: editingTxn, bookId: bookId)
            editingTxn.updatedAt = Date()
            txn = editingTxn
        } else {
            let newTxn = Txn(
                bookId: bookId,
                type: selectedType,
                amountMinor: effectiveAmountMinor,
                accountId: accountId,
                occurredAt: occurredAt,
                categoryId: selectedType == .transfer ? nil : selectedCategoryId,
                counterAccountId: selectedType == .transfer ? counterAccountId : nil,
                payee: payee.isEmpty ? nil : payee,
                note: note.isEmpty ? nil : note
            )
            context.insert(newTxn)
            applyReimbursable(to: newTxn, bookId: bookId)
            txn = newTxn
        }

        var impactedCreditAccounts: Set<UUID> = []
        if let previousCreditAccountId { impactedCreditAccounts.insert(previousCreditAccountId) }
        if selectedType == .transfer, let targetId = counterAccountId { impactedCreditAccounts.insert(targetId) }
        let effectiveTxns = allTxns.filter { $0.id != txn.id } + [txn]
        for targetId in impactedCreditAccounts {
            guard let card = accounts.first(where: { $0.id == targetId }), card.type.isCreditLike else { continue }
            StatementSettlementService.rebuild(
                accountId: targetId,
                transactions: effectiveTxns,
                statements: statements
            )
        }

        guard PersistenceGuard.save(context, "保存记账改动") else {
            saveError = "保存失败，已撤销本次改动"
            return
        }
        refreshBalances()

        Haptics.success()
        if let categoryId = selectedCategoryId {
            UserDefaults.standard.set(categoryId.uuidString, forKey: Self.lastCategoryKey)
        }
        UserDefaults.standard.set(accountId.uuidString, forKey: Self.lastAccountKey)

        let categoryName = filteredCategories.first { $0.id == selectedCategoryId }?.name ?? "已记录"
        onSaved?("\(categoryName) \(Money.format(amountMinor))")
        if let editSnapshot, let edited = editingTxn {
            let newCounterAccountId = edited.counterAccountId
            UndoCenter.shared.offer(message: "已修改这笔") { [context] in
                editSnapshot.apply(to: edited)
                guard let all = BalanceService.fetchAllTransactions(context) else { return }
                let fetchedAccounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
                BalanceService.refreshAll(accounts: fetchedAccounts, transactions: all)
                let creditIds = Set([previousCounterAccountId, newCounterAccountId].compactMap { $0 })
                guard !creditIds.isEmpty else { return }
                let fetchedStatements = (try? context.fetch(FetchDescriptor<Statement>())) ?? []
                for targetId in creditIds {
                    guard let card = fetchedAccounts.first(where: { $0.id == targetId }), card.type.isCreditLike else { continue }
                    StatementSettlementService.rebuild(accountId: targetId, transactions: all, statements: fetchedStatements)
                }
                PersistenceGuard.save(context, "撤销修改流水")
            }
        } else {
            onSavedTxn?(txn)
        }

        // 连续记账：新建流水时留在本页，保留分类/账户/时间，只清金额与文字。
        if keepGoingAfterSave, editingTxn == nil, selectedType != .transfer {
            resetForNextEntry()
            return
        }
        dismiss()
    }

    /// 连续记账时把「这一笔」的量清掉，其余选择保持不动。
    private func resetForNextEntry() {
        amountText = "0"
        accumMinor = nil
        pendingOp = nil
        expressionHint = ""
        note = ""
        payee = ""
        appliedSubcategory = nil
        isReimbursable = false
        occurredAt = Date()
        Haptics.success()
    }

    /// 勾了「可报销」就挂到当月草稿报销单，没有就新建
    private func applyReimbursable(to txn: Txn, bookId: UUID) {
        guard selectedType == .expense, isReimbursable else {
            txn.isReimbursable = false
            txn.claimId = nil
            return
        }
        txn.isReimbursable = true
        if txn.claimId == nil {
            txn.claimId = draftClaimId(bookId: bookId)
        }
    }

    private func draftClaimId(bookId: UUID) -> UUID {
        let monthKey = AppCalendar.monthKey(occurredAt)
        if let existing = claims.first(where: {
            $0.deletedAt == nil && $0.bookId == bookId
                && $0.status == .draft && $0.periodMonth == monthKey
        }) {
            return existing.id
        }
        let claim = Claim(bookId: bookId, title: "\(monthKey) 报销", periodMonth: monthKey)
        context.insert(claim)
        return claim.id
    }

    private func refreshBalances() {
        let all: [Txn]
        do {
            all = try context.fetch(FetchDescriptor<Txn>())
        } catch {
            // 读不出流水时绝不能按空库重算再落盘：那会把所有账户余额清零（D19/H11）。
            // 宁可这次不重算，下次打开 App 的启动校准会补上。
            saveError = "余额暂未重算：读取流水失败，下次打开会自动修正"
            return
        }
        BalanceService.refreshAll(accounts: accounts, transactions: all)
        PersistenceGuard.save(context, "保存记账改动")
    }

    // MARK: - 截图识别

    private func recognize(_ item: PhotosPickerItem) async {
        isRecognizing = true
        ocrHint = nil
        defer {
            isRecognizing = false
            photoItem = nil
        }

        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data) else {
            ocrHint = "读取图片失败"
            return
        }

        let lines: [OCRLine] = await withCheckedContinuation { continuation in
            OCRService.recognize(image) { continuation.resume(returning: $0) }
        }

        let parsed = ScreenshotParser.parse(lines: lines)
        if let amount = parsed.amountMinor {
            amountText = Money.rawText(amount)
        }
        if let parsedPayee = parsed.payee, payee.isEmpty {
            payee = parsedPayee
        }

        if parsed.amountMinor == nil {
            ocrHint = "没识别出金额，请手动输入"
        } else if parsed.confidence < 0.6 {
            ocrHint = "识别置信度较低，请核对金额"
        } else {
            ocrHint = "已识别：\(Money.format(parsed.amountMinor ?? 0))"
            Haptics.success()
        }
    }
}

/// 记账键盘：左侧 3 列数字（含小数点与退格），右侧一列「清空 / + / − / =」。
/// 加减是为了「午饭 28 + 咖啡 32」这种一次记多笔的日常场景，不必退出去再记一条。
struct EntryKeypad: View {
    let onDigit: (String) -> Void
    let onDot: () -> Void
    let onBackspace: () -> Void
    let onClear: () -> Void
    let onOperator: (String) -> Void
    let onEquals: () -> Void

    private let digitRows: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"]
    ]

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            VStack(spacing: Theme.Spacing.s) {
                ForEach(digitRows, id: \.self) { row in
                    HStack(spacing: Theme.Spacing.s) {
                        ForEach(row, id: \.self) { key in
                            keyButton(key) { onDigit(key) }
                        }
                    }
                }
                HStack(spacing: Theme.Spacing.s) {
                    keyButton(".") { onDot() }
                    keyButton("0") { onDigit("0") }
                    keyButton("⌫") { onBackspace() }
                }
            }

            VStack(spacing: Theme.Spacing.s) {
                keyButton("C", tint: Color.secondary) { onClear() }
                keyButton("+", tint: Theme.accent) { onOperator("+") }
                keyButton("−", tint: Theme.accent) { onOperator("-") }
                keyButton("=", tint: Theme.accent) { onEquals() }
            }
            .frame(width: 54)
        }
        .padding(.horizontal, Theme.Spacing.l)
    }

    private func keyButton(_ title: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.Fonts.keypad)
                .foregroundStyle(tint ?? .primary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }
}