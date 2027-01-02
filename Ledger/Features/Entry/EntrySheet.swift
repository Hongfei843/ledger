import SwiftUI
import SwiftData
import PhotosUI
import UIKit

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

    /// 金额输入唯一事实源：精确四则计算器（左到右结算、实时算式预览）。
    @State private var calculator: EntryCalculator
    @State private var selectedType: TxnType
    @State private var selectedCategoryId: UUID?
    @State private var selectedAccountId: UUID?
    @State private var counterAccountId: UUID?
    @State private var note: String
    @State private var payee: String
    @State private var occurredAt: Date
    @State private var isReimbursable: Bool
    @State private var photoItem: PhotosPickerItem?
    @State private var isRecognizing = false
    @State private var ocrHint: String?
    /// 连续记账偏好：点「保存」后若开启则留在当前页继续记；「再记一笔」按钮不看此开关，点了必继续。
    @AppStorage("entry.keepGoingAfterSave") private var keepGoingAfterSave = false
    @AppStorage(CategoryIcon.styleKey) private var iconStyleRaw = IconStyle.symbol.rawValue
    @AppStorage(BookScope.key) private var currentBookRaw = ""
    @State private var showSaveTemplate = false
    @State private var templateName = ""
    @State private var saveError: String?
    @State private var showAddAccount = false
    @State private var showAccountPicker = false
    @State private var accountSearch = ""
    /// 正在用系统键盘编辑的输入框：聚焦时隐藏自绘 K-5 键盘，避免两层键盘叠在一起。
    enum EntryField: Hashable { case payee, note }
    @FocusState private var focusedField: EntryField?
    @State private var accountUsage: [UUID: Int] = [:]
    @State private var showAddDetectedAccount = false
    @State private var showDiscardConfirm = false
    @State private var showDateSheet = false
    @State private var showQuickFill = false
    @State private var showCategoryManage = false
    @State private var showNewCategoryAlert = false
    @State private var newCategoryName = ""
    @State private var categoryActionError: String?
    @State private var renameTarget: Category?
    @State private var renameCategoryName = ""
    @State private var showRenameCategory = false
    @State private var iconTarget: Category?
    @State private var showIconPicker = false
    /// 打开面板并完成默认预填后的基线快照：自动带入的账户/分类不算用户未保存改动。
    @State private var baselineSnapshot: EntryFormSnapshot?
    /// 分类排序三档（默认固定序）；常用前置的频次快照只在本次打开面板时计算一次，面板开着绝不重排跳动。
    @State private var sortMode: CategorySortMode = CategorySortPreference.mode()
    @State private var categoryFrequency: [UUID: Int] = [:]
    @State private var didLoadCategoryFrequency = false
    /// 编辑流水改了分类后，用户勾选「记住该分类规则」才学习规则（绝不静默学习）。
    @State private var rememberCategoryRule = false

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

        let initialMinor: Int64
        if let editingTxn {
            initialMinor = editingTxn.amountMinor
        } else if let prefillAmount = prefill?.amountMinor, prefillAmount > 0 {
            initialMinor = prefillAmount
        } else {
            initialMinor = 0
        }

        _calculator = State(initialValue: EntryCalculator(initialMinor: initialMinor))
        _selectedType = State(initialValue: editingTxn?.type ?? .expense)
        _selectedCategoryId = State(initialValue: editingTxn?.categoryId)
        _selectedAccountId = State(initialValue: editingTxn?.accountId ?? prefill?.accountId)
        _counterAccountId = State(initialValue: editingTxn?.counterAccountId)
        _note = State(initialValue: editingTxn?.note ?? prefill?.note ?? "")
        _payee = State(initialValue: editingTxn?.payee ?? prefill?.payee ?? "")
        _occurredAt = State(initialValue: editingTxn?.occurredAt ?? prefill?.occurredAt ?? Date())
        _isReimbursable = State(initialValue: editingTxn?.isReimbursable ?? false)
        _ocrHint = State(initialValue: editingTxn == nil ? prefill?.hint : nil)
    }

    // MARK: - 兼容外部测试的静态转发（委托 EntryInputRules，行为不变）

    static func applyingSubcategory(_ next: String, to raw: String, previous: String?) -> String {
        EntryInputRules.applyingSubcategory(next, to: raw, previous: previous)
    }

    static func removingSubcategory(_ name: String, from raw: String) -> String {
        EntryInputRules.removingSubcategory(name, from: raw)
    }

    static func removingKnownSubcategoryPrefixes(from raw: String) -> String {
        EntryInputRules.removingKnownSubcategoryPrefixes(from: raw)
    }

    // MARK: - 数据与过滤

    private var currentBookId: UUID? { UUID(uuidString: currentBookRaw) }

    private func bookMatches(_ id: UUID) -> Bool { BookScope.matches(id, raw: currentBookRaw) }

    private var activeBooks: [Book] {
        books
            .filter { $0.deletedAt == nil && !$0.isArchived }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var currentBookName: String {
        let resolved = currentBookId ?? BookScope.currentId
        if let book = activeBooks.first(where: { $0.id == resolved }) { return book.name }
        return activeBooks.first(where: { $0.isDefault })?.name ?? activeBooks.first?.name ?? "默认账本"
    }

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

    private var filteredCategories: [Category] {
        Self.visibleCategories(
            from: categories,
            kind: selectedType == .income ? .income : .expense,
            rawBook: currentBookRaw,
            selectedCategoryId: selectedCategoryId,
            sortMode: sortMode,
            usageCounts: categoryFrequency
        )
    }

    /// 一级分类排序与可见性：默认固定种子顺序（sortOrder）养肌肉记忆；`.custom` 同样按 sortOrder；
    /// `.smartOnOpen` 按传入的近 90 天频次快照降序（同频次回退 sortOrder），快照不变时格子绝不乱跳。
    /// 「报销」为独立 chip 开关不建分类（仅兼容编辑历史旧流水时保留原选中项可见）；「转账」始终排除。
    static func visibleCategories(
        from all: [Category],
        kind: CategoryKind,
        rawBook: String,
        selectedCategoryId: UUID?,
        sortMode: CategorySortMode = .fixed,
        usageCounts: [UUID: Int] = [:]
    ) -> [Category] {
        let base = all.filter {
            $0.deletedAt == nil && !$0.isArchived && $0.kind == kind
                && BookScope.matches($0.bookId, raw: rawBook)
                && $0.name != "转账"
                && ($0.name != "报销" || $0.id == selectedCategoryId)
        }
        switch sortMode {
        case .fixed, .custom:
            return base.sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        case .smartOnOpen:
            return base.sorted { lhs, rhs in
                let lCount = usageCounts[lhs.id] ?? 0
                let rCount = usageCounts[rhs.id] ?? 0
                if lCount != rCount { return lCount > rCount }
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                if lhs.name != rhs.name { return lhs.name < rhs.name }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }
    }

    private func reloadAccountUsage() {
        accountUsage = AccountUsageService.usageCounts(txns: allTxns)
    }

    /// 账户里是否已有 OCR 识别到的那张卡（prefill 传入的识别信息）。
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



    private var selectedAccount: Account? {
        filteredAccounts.first { $0.id == selectedAccountId }
    }

    private var selectedAccountName: String {
        selectedAccount?.name ?? "选择账户"
    }

    /// 金额有效值：直接采用计算器从左到右实时结算值（除零/溢出时为 0，canSave 同时拦截 nil）。
    private var effectiveAmountMinor: Int64 {
        calculator.effectiveMinor ?? 0
    }

    private var expressionHint: String {
        calculator.previewText
    }

    private var canSave: Bool {
        guard let effective = calculator.effectiveMinor,
              effective > 0,
              !calculator.hasError,
              let accountId = selectedAccountId,
              filteredAccounts.contains(where: { $0.id == accountId }) else { return false }
        if selectedType == .transfer {
            return counterAccountId != nil && counterAccountId != accountId
        }
        guard let categoryId = selectedCategoryId,
              filteredCategories.contains(where: { $0.id == categoryId }) else { return false }
        return true
    }

    private var saveButtonTitle: String {
        if canSave { return "保存 \(Money.format(effectiveAmountMinor))" }
        return calculator.hasError ? "检查金额" : "输入金额后保存"
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            mainStack
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background { Theme.pageBackground.ignoresSafeArea() }
                .interactiveDismissDisabled(isDirty)
                .toolbar(.hidden, for: .navigationBar)
                // 系统键盘弹出时给一个「完成」：收起键盘后自绘 K-5 键盘自动回来。
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("完成") { focusedField = nil }
                            .fontWeight(.semibold)
                    }
                }
        }
        .background(Theme.pageBackground.ignoresSafeArea())
    }

    private var mainStack: some View {
        withAlerts(
            withPresentations(
                VStack(spacing: 0) {
                    entryHeader

                    if editingTxn == nil, let detected = detectedPaymentDraft, detectedMatchedAccount == nil {
                        EntryDetectedPaymentBanner(detected: detected, onAdd: { showAddDetectedAccount = true })
                    }

                    middleRegion

                    inlineInfoRow

                    amountCard

                    bottomBar
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            )
            .onAppear(perform: handleAppear)
            .onChange(of: selectedType) { _, _ in reconcileAfterTypeChange() }
            .onChange(of: currentBookRaw) { _, _ in prepareDefaults() }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task { await recognize(item) }
            }
            .onChange(of: allTxns.count) { _, _ in reloadAccountUsage() }
        )
    }

    // MARK: - 1. 顶栏（× 纸面圆钮 + 类型分段 + 截图识别 + 更多）

    private var entryHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                HStack {
                    cancelButton
                }
                .frame(width: 88, alignment: .leading)
                typeSegmentedControl
                HStack(spacing: 0) {
                    ocrButton
                    moreMenu
                }
                .frame(width: 88, alignment: .trailing)
            }
            .padding(.horizontal, Theme.Spacing.s)

            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    cancelButton
                    Spacer(minLength: 0)
                    ocrButton
                    moreMenu
                }
                .padding(.horizontal, Theme.Spacing.l)
                HStack {
                    Spacer(minLength: 0)
                    typeSegmentedControl
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Theme.Spacing.l)
            }
        }
        .frame(maxWidth: .infinity)
        .background(Theme.pageBackground)
    }

    private var cancelButton: some View {
        Button {
            requestClose()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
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
        .buttonStyle(.plain)
        .accessibilityIdentifier("entry.cancel")
        .accessibilityLabel("取消")
        .accessibilityHint(isDirty ? "有未保存输入，点按确认放弃" : "关闭记一笔")
    }

    private var typeSegmentedControl: some View {
        let options = [TxnType.expense, .income, .transfer].map { type in
            LedgerSegmentedOption(
                value: type,
                title: typeTitle(type),
                accessibilityLabel: "记账类型：\(typeTitle(type))"
            )
        }
        return LedgerSegmentedControl(
            options: options,
            selection: $selectedType,
            onSelect: { _ in Haptics.selection() }
        )
        .fixedSize(horizontal: true, vertical: false)
    }

    private var ocrButton: some View {
        PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
            ZStack {
                if isRecognizing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
            }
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
        .accessibilityLabel("从截图识别")
    }

    private var moreMenu: some View {
        Menu {
            Button {
                showQuickFill = true
            } label: {
                Label("语音 / 文字快速填入", systemImage: "mic")
            }

            // 编辑已有流水时不提供切换账本：避免跨账本账户/报销单错挂，也避免取消编辑却改了全局当前账本
            if !activeBooks.isEmpty && editingTxn == nil {
                Menu {
                    ForEach(activeBooks, id: \.id) { book in
                        Button {
                            switchBook(book)
                        } label: {
                            HStack {
                                Text("\(book.iconEmoji) \(book.name)")
                                if book.id.uuidString == (currentBookId?.uuidString ?? BookScope.currentId?.uuidString) {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label("切换账本（当前：\(currentBookName)）", systemImage: "books.vertical")
                }
            }

            if !activeTemplates.isEmpty {
                Menu {
                    ForEach(activeTemplates, id: \.id) { template in
                        Button {
                            applyTemplate(template)
                        } label: {
                            if let amount = template.amountMinor, amount > 0 {
                                Text("\(template.name) · \(Money.format(amount))")
                            } else {
                                Text(template.name)
                            }
                        }
                    }
                } label: {
                    Label("套用常用组合", systemImage: "bolt")
                }
            }

            Button {
                templateName = defaultTemplateName()
                showSaveTemplate = true
            } label: {
                Label("保存为常用组合", systemImage: "bolt.badge.plus")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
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
        .accessibilityLabel("更多设置与账本")
    }

    // MARK: - 2. L-B 主卡（金额 + 账户同卡并排，下一行小时间胶囊 + 备注）

    /// 金额卡与账户卡左右并列的两张独立卡片（不再嵌套），紧贴键盘上方方便边按边看金额。
    private var amountCard: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.s) {
            amountOnlyCard
            accountSummaryButton
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, 1)
    }

    private var amountOnlyCard: some View {
        amountLeadingBlock
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 60, maxHeight: 60, alignment: .leading)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }

    private var amountLeadingBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(Money.symbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Text(calculator.displayText)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
            }
            amountCaptionLine
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("金额，\(calculator.displayText) 元")
        .accessibilityValue(expressionHint.isEmpty ? "" : expressionHint)
    }

    @ViewBuilder
    private var amountCaptionLine: some View {
        if let error = calculator.errorMessage {
            Text(error)
                .font(Theme.Fonts.micro)
                .foregroundStyle(Theme.danger)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 14, alignment: .leading)
        } else if !expressionHint.isEmpty {
            Text(expressionHint)
                .font(Theme.Fonts.micro)
                .foregroundStyle(Theme.accent)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, minHeight: 14, alignment: .leading)
        } else if let ocrHint {
            Text(ocrHint)
                .font(Theme.Fonts.micro)
                .foregroundStyle(Theme.warning)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 14, alignment: .leading)
        } else {
            Text("金额（可四则，从左到右）")
                .font(Theme.Fonts.micro)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 14, alignment: .leading)
        }
    }

    /// 右上账户两行块：宽 136pt，名称可缩但卡尾 fixedSize 永不截断；第二行余额/欠款口径。
    private var accountSummaryButton: some View {
        Button {
            focusedField = nil
            accountSearch = ""
            showAccountPicker = true
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 3) {
                    if let account = selectedAccount {
                        Text(account.name)
                            .font(Theme.Fonts.footnoteStrong)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        if let tail = account.cardTail, !tail.isEmpty {
                            Text("·\(tail)")
                                .font(Theme.Fonts.footnoteStrong)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .fixedSize()
                                .layoutPriority(1)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .fixedSize()
                            .layoutPriority(1)
                    } else {
                        Text(selectedType == .transfer ? "转出账户" : "选择账户")
                            .font(Theme.Fonts.footnoteStrong)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text(selectedAccount.map { EntryAccountFormat.balanceCaption($0) } ?? (selectedType == .transfer ? "点选转出账户" : "点选支付账户"))
                    .font(Theme.Fonts.small)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, Theme.Spacing.s)
            .frame(width: 140, height: 60)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("账户，\(selectedAccount?.displayName ?? "未选择")，\(selectedAccount.map { EntryAccountFormat.balanceCaption($0) } ?? "")")
    }

    private var timeCapsuleButton: some View {
        Button {
            focusedField = nil
            showDateSheet = true
        } label: {
            HStack(spacing: 3) {
                Text(shortDateTitle)
                    .font(Theme.Fonts.smallStrong)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(Theme.accent)
            .dynamicTypeSize(.medium ... .xxLarge)
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("记账日期，\(shortDateTitle)")
    }

    private var noteUnderlineInput: some View {
        TextField("备注", text: $note)
            .font(Theme.Fonts.callout)
            .dynamicTypeSize(.medium ... .xxLarge)
            .foregroundStyle(.primary)
            .focused($focusedField, equals: .note)
            .submitLabel(.done)
            .onSubmit { focusedField = nil }
            .padding(.horizontal, 8)
            .frame(minHeight: 32)
            .background(
                Theme.cardBackground,
                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(focusedField == .note ? Theme.accent : Theme.hairline, lineWidth: focusedField == .note ? 1 : 0.5)
                    .allowsHitTesting(false)
            }
            .frame(minHeight: 44)
            .accessibilityLabel("备注")
    }

    private var shortDateTitle: String {
        let now = Date()
        if AppCalendar.isSameDay(occurredAt, now) { return "今天" }
        if let yesterday = AppCalendar.gregorian.date(byAdding: .day, value: -1, to: now),
           AppCalendar.isSameDay(occurredAt, yesterday) {
            return "昨天"
        }
        if let beforeYesterday = AppCalendar.gregorian.date(byAdding: .day, value: -2, to: now),
           AppCalendar.isSameDay(occurredAt, beforeYesterday) {
            return "前天"
        }
        let comps = AppCalendar.gregorian.dateComponents([.month, .day], from: occurredAt)
        return "\(comps.month ?? 1)月\(comps.day ?? 1)日"
    }

    // MARK: - 3. 中部弹性区（分类独立大区 / 转账账户 / 空账户提示）

    @ViewBuilder
    private var middleRegion: some View {
        if filteredAccounts.isEmpty {
            VStack(spacing: Theme.Spacing.s) {
                Spacer(minLength: 0)
                Image(systemName: "wallet.bifold")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                Text("当前账本还没有可用账户")
                    .font(Theme.Fonts.bodyStrong)
                    .foregroundStyle(.primary)
                Button("先添加账户") { showAddAccount = true }
                    .font(Theme.Fonts.footnoteStrong)
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, Theme.Spacing.l)
                    .frame(minHeight: 44)
                    .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, Theme.Spacing.l)
        } else if selectedType == .transfer {
            EntryTransferAccountsSection(
                accounts: filteredAccounts,
                selectedAccountId: $selectedAccountId,
                counterAccountId: $counterAccountId
            )
        } else {
            categorySectionHeader
            categoryScroll
        }
    }

    /// 分类区标题行：左标题 + 右侧「＋新建」（不占网格格位）+ 严格 3 项 ⚙ 小配置 Menu。
    private var categorySectionHeader: some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(selectedType == .income ? "收入分类" : "支出分类")
                .font(Theme.Fonts.cardTitle)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: Theme.Spacing.xs)

            Button {
                newCategoryName = ""
                showNewCategoryAlert = true
            } label: {
                Text("＋新建")
                    .font(Theme.Fonts.smallStrong)
                    .foregroundStyle(Theme.accent)
                    .dynamicTypeSize(.medium ... .xxLarge)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Theme.accentSoft, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("新建一级分类")

            categorySettingsMenu
        }
        .padding(.horizontal, Theme.Spacing.l)
        .frame(minHeight: 40)
    }

    private var categorySettingsMenu: some View {
        Menu {
            Toggle(isOn: $keepGoingAfterSave) {
                Label("连续记账", systemImage: "repeat")
            }
            Button {
                let next: IconStyle = iconStyleRaw == IconStyle.symbol.rawValue ? .emoji : .symbol
                iconStyleRaw = next.rawValue
                Haptics.selection()
            } label: {
                Label(
                    iconStyleRaw == IconStyle.symbol.rawValue ? "图标改为 Emoji" : "图标改为线条图标",
                    systemImage: "paintpalette"
                )
            }
            Button {
                showCategoryManage = true
            } label: {
                Label("管理分类与排序…", systemImage: "slider.horizontal.3")
            }
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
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
        .accessibilityLabel("分类小配置")
    }

    /// 分类网格唯一行/列间距：与 K-5 键盘横向间距同为 6pt，左右边距同为 16pt，实现 5 列像素级竖向对齐。
    private static let categoryGridSpacing: CGFloat = 4

    private var categoryColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: Self.categoryGridSpacing), count: CategoryGridMetrics.compactColumns)
    }

    private var categoryScroll: some View {
        ScrollView(showsIndicators: false) {
            LazyVGrid(columns: categoryColumns, alignment: .leading, spacing: Self.categoryGridSpacing) {
                ForEach(filteredCategories, id: \.id) { category in
                    EntryCategoryCell(
                        category: category,
                        isSelected: selectedCategoryId == category.id,
                        onSelect: {
                            focusedField = nil
                            selectedCategoryId = category.id
                            Haptics.selection()
                        },
                        onRename: { beginRenameCategory(category) },
                        onEditIcon: {
                            iconTarget = category
                            showIconPicker = true
                        }
                    )
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, 2)
            .padding(.bottom, Theme.Spacing.xs)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - 4. 时间 / 备注 / 商家 / 报销 一行紧凑功能胶囊（始终一行，不折行）

    private var inlineInfoRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.s) {
                timeCapsuleButton
                noteUnderlineInput
                    .frame(minWidth: 68, idealWidth: 92, maxWidth: 150)
                if selectedType != .transfer {
                    payeeUnderlineInput
                        .frame(minWidth: 68, idealWidth: 92, maxWidth: 150)
                }
                if selectedType == .expense {
                    reimburseButton
                }
                if canOfferRememberRule {
                    rememberRuleChip
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(minHeight: 44)
    }

    private var payeeUnderlineInput: some View {
        TextField("商家", text: $payee)
            .font(Theme.Fonts.callout)
            .dynamicTypeSize(.medium ... .xxLarge)
            .foregroundStyle(.primary)
            .focused($focusedField, equals: .payee)
            .submitLabel(.done)
            .onSubmit { focusedField = nil }
            .padding(.horizontal, 8)
            .frame(minHeight: 32)
            .background(
                Theme.cardBackground,
                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(focusedField == .payee ? Theme.accent : Theme.hairline, lineWidth: focusedField == .payee ? 1 : 0.5)
                    .allowsHitTesting(false)
            }
            .frame(minHeight: 44)
            .accessibilityLabel("商家 / 对方")
    }

    /// 编辑已有支出流水且改换了分类时，才提供「记住该分类规则」勾选（默认不勾，绝不静默学习）。
    private var canOfferRememberRule: Bool {
        editingTxn != nil && selectedType == .expense && selectedCategoryId != nil
            && editingTxn?.categoryId != selectedCategoryId
    }

    private var rememberRuleChip: some View {
        Button {
            rememberCategoryRule.toggle()
            Haptics.selection()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: rememberCategoryRule ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11, weight: .semibold))
                Text("记住该分类规则")
                    .font(Theme.Fonts.smallStrong)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(rememberCategoryRule ? Theme.accent : Theme.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(
                rememberCategoryRule ? Theme.accentSoft : Theme.cardBackground,
                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(rememberCategoryRule ? Theme.accent : Theme.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("记住该分类规则")
        .accessibilityAddTraits(rememberCategoryRule ? .isSelected : [])
    }

    private var reimburseButton: some View {
        Button {
            isReimbursable.toggle()
            Haptics.selection()
        } label: {
            Text("报销")
                .font(Theme.Fonts.smallStrong)
                .dynamicTypeSize(.medium ... .xxLarge)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(
                    isReimbursable ? Theme.accentSoft : Theme.cardBackground,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        .strokeBorder(isReimbursable ? Theme.accent : Theme.hairline, lineWidth: isReimbursable ? 1 : 0.5)
                        .allowsHitTesting(false)
                }
                .foregroundStyle(isReimbursable ? Theme.accent : Theme.textSecondary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("可报销")
        .accessibilityAddTraits(isReimbursable ? .isSelected : [])
        .accessibilityValue(isReimbursable ? "已开启" : "未开启")
    }

    // 账户选择弹层 / 日期弹层 / 转账区 / 分类格 / 图标面板已拆为独立子视图，见 EntryLBSections.swift。

    // MARK: - 5. 底部 K-5 键盘 + 「再记一笔 / 保存」双按钮

    private var bottomBar: some View {
        VStack(spacing: Theme.Spacing.s) {
            if focusedField == nil {
                EntryK5Keypad(
                    activeOperator: calculator.waitingForOperand ? calculator.pendingOp : nil,
                    onDigit: handleDigit,
                    onDecimal: handleDecimalPoint,
                    onOperator: handleOperator,
                    onClear: handleClear,
                    onBackspace: handleBackspace,
                    onEquals: handleEquals
                )
                .padding(.horizontal, Theme.Spacing.l)
            }

            HStack(spacing: Theme.Spacing.s) {
                if editingTxn == nil {
                    Button {
                        save(continueAdding: true)
                    } label: {
                        Text("再记一笔")
                            .font(Theme.Fonts.bodyStrong)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .padding(.horizontal, 4)
                            .foregroundStyle(canSave ? Theme.accent : Theme.textTertiary)
                            .frame(width: 116)
                            .frame(minHeight: 48)
                            .background(
                                Theme.cardBackground,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                                    .strokeBorder(canSave ? Theme.accent.opacity(0.35) : Theme.hairline, lineWidth: 0.8)
                                    .allowsHitTesting(false)
                            }
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(!canSave)
                    .accessibilityIdentifier("entry.saveAndNew")
                    .accessibilityLabel("再记一笔")

                    Button {
                        save(continueAdding: false)
                    } label: {
                        saveButtonLabel
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(!canSave)
                    .accessibilityLabel(saveButtonTitle)
                } else {
                    Button {
                        save(continueAdding: false)
                    } label: {
                        saveButtonLabel
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(!canSave)
                    .accessibilityLabel(saveButtonTitle)
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
        }
        .padding(.top, 4)
        .padding(.bottom, Theme.Spacing.s)
        .background(Theme.pageBackground.ignoresSafeArea(edges: .bottom))
    }

    private var saveButtonLabel: some View {
        Text(saveButtonTitle)
            .font(Theme.Fonts.bodyStrong)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 48)
            .background(
                canSave ? Theme.accentSolid : Theme.subtleBackground,
                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            )
            .foregroundStyle(canSave ? Color.white : Theme.textTertiary)
    }

    // MARK: - Presentations & Alerts 装配（拆分修饰链降低类型检查负担）

    private func withPresentations<V: View>(_ content: V) -> some View {
        content
            .sheet(isPresented: $showAccountPicker) {
                EntryAccountPickerSheet(
                    accounts: filteredAccounts,
                    selectedAccountId: $selectedAccountId
                )
            }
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
            .sheet(isPresented: $showDateSheet) {
                EntryDatePickerSheet(occurredAt: $occurredAt)
            }
            .sheet(isPresented: $showQuickFill) {
                EntryQuickFillSheet(onText: applyQuickFillText)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showCategoryManage, onDismiss: {
                sortMode = CategorySortPreference.mode()
                if sortMode == .smartOnOpen {
                    categoryFrequency = CategorySortPreference.makeFrequencySnapshot(context: context)
                }
            }) {
                NavigationStack {
                    CategoryManageView(headerMode: .sheet)
                }
                .presentationDetents([.large])
            }
            .sheet(isPresented: $showIconPicker) {
                if let category = iconTarget {
                    EntryCategoryIconSheet(category: category)
                        .presentationDetents([.medium])
                }
            }
            .confirmationDialog("放弃本次记账？", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
                Button("放弃本次记账", role: .destructive) {
                    dismiss()
                }
                Button("继续记账", role: .cancel) {}
            } message: {
                Text("已输入的金额和选择将清除，不会保存。")
            }
    }

    private func withAlerts<V: View>(_ content: V) -> some View {
        content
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
            .alert("新建一级分类", isPresented: $showNewCategoryAlert) {
                TextField("分类名称", text: $newCategoryName)
                Button("创建并选中") { createAndSelectCategory() }
                Button("取消", role: .cancel) { newCategoryName = "" }
            } message: {
                Text("创建后自动选中；长按网格里的分类可改名称或图标。")
            }
            .alert("修改分类名称", isPresented: $showRenameCategory) {
                TextField("分类名称", text: $renameCategoryName)
                Button("保存") { renameSelectedCategory() }
                Button("取消", role: .cancel) { renameTarget = nil }
            } message: {
                Text("只修改分类显示名称，不改变历史流水金额。")
            }
            .alert("提示", isPresented: Binding(
                get: { categoryActionError != nil },
                set: { if !$0 { categoryActionError = nil } }
            )) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text(categoryActionError ?? "")
            }
    }

    // MARK: - 类型标题与副作用协调

    private func typeTitle(_ type: TxnType) -> String {
        type.displayName
    }

    /// onChange(of: selectedType)：只做无副作用的分类/账户合法性修正与转账对手账户兜底，不在这里震动。
    private func reconcileAfterTypeChange() {
        if selectedType != .transfer,
           !filteredCategories.contains(where: { $0.id == selectedCategoryId }) {
            selectedCategoryId = filteredCategories.first?.id
        }
        if selectedAccountId == nil || !filteredAccounts.contains(where: { $0.id == selectedAccountId }) {
            selectedAccountId = filteredAccounts.first?.id
        }
        if selectedType == .transfer {
            if counterAccountId == nil || counterAccountId == selectedAccountId {
                counterAccountId = transferTargets.first?.id
            }
        }
        // 不在这里重置 isReimbursable：切去看一眼收入再切回来，勾选状态保留。
    }

    private func handleAppear() {
        reloadAccountUsage()
        loadCategorySortSnapshotIfNeeded()
        prepareDefaults()
        if baselineSnapshot == nil {
            baselineSnapshot = makeFormSnapshot()
        }
    }

    /// 每次打开记一笔面板只取一次排序快照：常用前置按近 90 天频次排好后，面板开着绝不因保存/点选跳动。
    private func loadCategorySortSnapshotIfNeeded() {
        sortMode = CategorySortPreference.mode()
        guard !didLoadCategoryFrequency else { return }
        didLoadCategoryFrequency = true
        if sortMode == .smartOnOpen {
            categoryFrequency = CategorySortPreference.makeFrequencySnapshot(context: context)
        } else {
            categoryFrequency = [:]
        }
    }

    private func switchBook(_ book: Book) {
        guard editingTxn == nil else { return }
        guard book.id.uuidString != currentBookRaw else { return }
        BookScope.setCurrent(book.id)
        currentBookRaw = book.id.uuidString
        // 切换账本时清掉旧账本选择引用，由 prepareDefaults 立即填入新账本可用默认项。
        selectedCategoryId = nil
        selectedAccountId = nil
        counterAccountId = nil
        prepareDefaults()
        Haptics.selection()
    }

    // MARK: - 脏检查与关闭确认

    private func makeFormSnapshot() -> EntryFormSnapshot {
        EntryFormSnapshot(
            type: selectedType,
            amountMinor: calculator.effectiveMinor ?? 0,
            hasPendingCalculation: calculator.pendingOp != nil,
            categoryId: selectedType == .transfer ? nil : selectedCategoryId,
            accountId: selectedAccountId,
            counterAccountId: selectedType == .transfer ? counterAccountId : nil,
            occurredAt: occurredAt,
            isReimbursable: selectedType == .expense ? isReimbursable : false,
            payee: payee,
            note: note
        )
    }

    private var isDirty: Bool {
        let current = makeFormSnapshot()
        if let baseline = baselineSnapshot {
            return EntryFormSnapshot.isFormDirty(current: current, baseline: baseline)
        }
        return EntryFormSnapshot.fallbackNewFormIsDirty(
            amountMinor: current.amountMinor,
            payee: current.payee,
            note: current.note
        )
    }

    private func requestClose() {
        focusedField = nil
        if isDirty {
            showDiscardConfirm = true
        } else {
            dismiss()
        }
    }

    // MARK: - K-5 键盘动作

    private func handleDigit(_ digit: String) {
        focusedField = nil
        calculator.inputDigit(digit)
        Haptics.tap()
    }

    private func handleDecimalPoint() {
        focusedField = nil
        calculator.inputDecimalPoint()
        Haptics.tap()
    }

    private func handleOperator(_ op: CalcOp) {
        focusedField = nil
        let outcome = calculator.applyOperator(op)
        if outcome.isSuccess {
            Haptics.tap()
        } else {
            Haptics.warning()
        }
    }

    private func handleClear() {
        focusedField = nil
        calculator.clearAll()
        Haptics.warning()
    }

    private func handleBackspace() {
        focusedField = nil
        calculator.backspace()
        Haptics.tap()
    }

    private func handleEquals() {
        focusedField = nil
        let outcome = calculator.equals()
        if outcome.isSuccess {
            Haptics.success()
        } else {
            Haptics.warning()
        }
    }

    // MARK: - 常用组合

    private var activeTemplates: [QuickTemplate] {
        templates
            .filter { $0.deletedAt == nil && bookMatches($0.bookId) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private func applyTemplate(_ template: QuickTemplate) {
        guard let selection = QuickTemplateService.selection(from: template, accounts: accounts, categories: categories) else { return }

        selectedType = selection.type
        if let amount = selection.amountMinor {
            calculator.setAmountMinor(amount)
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
        focusedField = nil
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
        if parts.isEmpty, let account = selectedAccount {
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
            amountMinor: effectiveAmountMinor > 0 ? effectiveAmountMinor : nil,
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

    // MARK: - 分类新建 / 改名

    private func createAndSelectCategory() {
        let clean = EntryCategoryRules.sanitizedName(newCategoryName)
        newCategoryName = ""
        guard selectedType != .transfer else { return }
        let kind: CategoryKind = selectedType == .income ? .income : .expense
        let bookId = currentBookId ?? BookScope.currentId ?? books.first(where: { $0.isDefault })?.id ?? books.first?.id ?? UUID()

        let sameKind = categories.filter {
            $0.deletedAt == nil && !$0.isArchived && $0.kind == kind && $0.bookId == bookId
        }
        let candidates = sameKind.map { EntryCategoryCandidate(id: $0.id, name: $0.name) }

        if clean.isEmpty {
            return
        }
        // 已有同名活跃分类：直接选中已有分类，绝不重复建。
        if let existingId = EntryCategoryRules.existingCategoryId(for: clean, in: candidates) {
            selectedCategoryId = existingId
            Haptics.selection()
            return
        }

        let maxOrder = sameKind.map(\.sortOrder).max() ?? 0
        let created = Category(
            bookId: bookId,
            name: clean,
            kind: kind,
            iconEmoji: EntryCategoryRules.suggestedEmoji(for: clean),
            colorHex: EntryCategoryRules.colorHex(forExistingCount: sameKind.count),
            sortOrder: maxOrder + 1
        )
        context.insert(created)
        guard PersistenceGuard.save(context, "记一笔新建分类") else {
            categoryActionError = "分类保存失败，请稍后重试"
            return
        }
        selectedCategoryId = created.id
        Haptics.success()
    }

    private func beginRenameCategory(_ category: Category) {
        renameTarget = category
        renameCategoryName = category.name
        showRenameCategory = true
    }

    private func renameSelectedCategory() {
        guard let target = renameTarget else { return }
        renameTarget = nil
        let clean = EntryCategoryRules.sanitizedName(renameCategoryName)
        guard !clean.isEmpty, clean != target.name else { return }
        target.name = clean
        target.updatedAt = Date()
        guard PersistenceGuard.save(context, "记一笔修改分类名称") else {
            categoryActionError = "分类名称保存失败，请稍后重试"
            return
        }
        Haptics.success()
    }

    // MARK: - 逻辑与保存

    private func prepareDefaults() {
        if selectedAccountId == nil, let detected = detectedMatchedAccount {
            selectedAccountId = detected.id
        }
        if selectedAccountId == nil {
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
        if selectedType != .transfer {
            if selectedCategoryId == nil {
                if let raw = UserDefaults.standard.string(forKey: Self.lastCategoryKey),
                   let lastId = UUID(uuidString: raw),
                   filteredCategories.contains(where: { $0.id == lastId }) {
                    selectedCategoryId = lastId
                } else {
                    selectedCategoryId = filteredCategories.first?.id
                }
            } else if !filteredCategories.contains(where: { $0.id == selectedCategoryId }) {
                selectedCategoryId = filteredCategories.first?.id
            }
        }
        if selectedType == .transfer,
           counterAccountId == nil || counterAccountId == selectedAccountId {
            counterAccountId = transferTargets.first?.id
        }
    }

    private static let lastCategoryKey = "entry.lastCategoryId"
    private static let lastAccountKey = "entry.lastAccountId"

    private func save(continueAdding: Bool) {
        // 与旧版「未结算加减保存时自动并入」一致：保存前先按 = 结算，再取最终入账金额。
        if calculator.pendingOp != nil {
            let outcome = calculator.equals()
            if !outcome.isSuccess {
                ocrHint = outcome.error?.message ?? calculator.errorMessage
            }
        }
        guard canSave, let accountId = selectedAccountId else { return }
        let savedMinor = effectiveAmountMinor
        let bookId = currentBookId ?? BookScope.currentId ?? books.first?.id ?? UUID()
        let previousCreditAccountId = editingTxn?.type == .transfer ? editingTxn?.counterAccountId : nil
        let editSnapshot = editingTxn.map { TxnEditSnapshot(txn: $0) }
        let previousCounterAccountId = editingTxn?.counterAccountId

        let txn: Txn
        if let editingTxn {
            editingTxn.type = selectedType
            editingTxn.amountMinor = savedMinor
            editingTxn.accountId = accountId
            editingTxn.counterAccountId = selectedType == .transfer ? counterAccountId : nil
            editingTxn.categoryId = selectedType == .transfer ? nil : selectedCategoryId
            // 手动确认保存（或改换分类）的非转账流水锁定分类，避免后台规则回放误改；转账保持不锁
            editingTxn.isCategoryLocked = selectedType != .transfer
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
                amountMinor: savedMinor,
                accountId: accountId,
                occurredAt: occurredAt,
                categoryId: selectedType == .transfer ? nil : selectedCategoryId,
                counterAccountId: selectedType == .transfer ? counterAccountId : nil,
                payee: payee.isEmpty ? nil : payee,
                note: note.isEmpty ? nil : note
            )
            context.insert(newTxn)
            // 手动记一笔保存的非转账分类视为用户确认过，锁定防后台规则误改；转账流水保持 false
            newTxn.isCategoryLocked = selectedType != .transfer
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

        // 用户显式勾选「记住该分类规则」时才学习：keyword 取商家或备注非空文本；
        // save: false 只写内存，随下面 PersistenceGuard.save 一起原子提交，外层保存失败会一起回滚。
        if rememberCategoryRule, selectedType == .expense, let categoryId = selectedCategoryId {
            let trimmedPayee = payee.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
            let keyword = trimmedPayee.isEmpty ? trimmedNote : trimmedPayee
            if !keyword.isEmpty {
                try? RuleHubStore.rememberRule(
                    context: context,
                    keyword: keyword,
                    categoryId: categoryId,
                    kind: .expense,
                    bookId: bookId,
                    asUserConfirmed: true,
                    save: false
                )
            }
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

        let categoryName = filteredCategories.first { $0.id == selectedCategoryId }?.name
            ?? (selectedType == .transfer ? "转账" : "已记录")
        onSaved?("\(categoryName) \(Money.format(savedMinor))")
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

        // 编辑模式永远保存并关闭；新建模式按「再记一笔」显式动作或「连续记账」偏好决定留页。
        if editingTxn != nil {
            dismiss()
            return
        }
        if continueAdding {
            resetForNextEntry()
            return
        }
        if keepGoingAfterSave, selectedType != .transfer {
            resetForNextEntry()
            return
        }
        dismiss()
    }

    /// 连续记账：清掉「这一笔」的金额与文字，保留类型、分类、账户；同步刷新脏检查基线。
    private func resetForNextEntry() {
        calculator.resetForNextEntry()
        note = ""
        payee = ""
        rememberCategoryRule = false
        isReimbursable = false
        occurredAt = Date()
        ocrHint = nil
        focusedField = nil
        baselineSnapshot = makeFormSnapshot()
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
            calculator.setAmountMinor(amount)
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

    // MARK: - 语音 / 文字快速填入

    /// 唯一解析入口：走统一本地记账解析桥（口语金额内核 + 旧商家/规则/账户匹配 + 余额陈述拦截）。
    static func parseQuickFillInput(
        _ text: String,
        catalog: CaptureCatalog,
        now: Date = Date()
    ) -> EntryQuickFillInput {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = UnifiedEntryParser.parseDraft(trimmed, catalog: catalog, source: .voice, now: now)
        return EntryQuickFillInput(draft: draft)
    }

    /// 把语音 / 文字解析结果只映射进当前记一笔表单（绝不在这里直接保存入账、绝不改余额或建账户）。
    func applyQuickFillText(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let bookId = currentBookId ?? BookScope.currentId
        let catalog = CaptureCatalog.load(
            context: context,
            bookId: bookId,
            lastAccountId: selectedAccountId,
            lastCategoryId: selectedCategoryId
        )
        let input = Self.parseQuickFillInput(trimmed, catalog: catalog, now: Date())
        let targetType = EntryQuickFillPlan.resolvedType(for: input.typeRaw)
        let kind: CategoryKind = targetType == .income ? .income : .expense

        let categoryCandidates = categories
            .filter {
                $0.deletedAt == nil && !$0.isArchived && $0.kind == kind && bookMatches($0.bookId)
                    && $0.name != "转账" && $0.name != "报销"
            }
            .sorted { $0.sortOrder < $1.sortOrder }
            .map { EntryQuickFillCandidate(id: $0.id, name: $0.name) }
        let accountCandidates = filteredAccounts.map {
            EntryQuickFillCandidate(id: $0.id, name: $0.displayName)
        }

        let patch = EntryQuickFillPlan.makePatch(
            input: input,
            candidateCategories: categoryCandidates,
            candidateAccounts: accountCandidates
        )

        focusedField = nil
        selectedType = patch.type
        if let amount = patch.amountMinor {
            calculator.setAmountMinor(amount)
        }
        if let nextPayee = patch.payee {
            payee = nextPayee
        }
        if let nextNote = patch.note {
            note = nextNote
        }
        if let nextDate = patch.occurredAt {
            occurredAt = nextDate
        }
        if let nextAccountId = patch.accountId {
            selectedAccountId = nextAccountId
        } else if !filteredAccounts.contains(where: { $0.id == selectedAccountId }) {
            selectedAccountId = filteredAccounts.first?.id
        }

        if patch.type == .transfer {
            if counterAccountId == nil || counterAccountId == selectedAccountId {
                counterAccountId = transferTargets.first?.id
            }
        } else if let nextCategoryId = patch.categoryId {
            selectedCategoryId = nextCategoryId
        } else if !filteredCategories.contains(where: { $0.id == selectedCategoryId }) {
            selectedCategoryId = filteredCategories.first?.id
        }

        ocrHint = patch.hint
        Haptics.success()
    }
}
