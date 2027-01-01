import SwiftUI
import SwiftData
import UIKit

/// 统一确认卡：四路输入（语音 / 截图 / 快捷指令 / 链接）产出的 CaptureDraft 都在这里核对后入账。
/// 置信度低的字段自动高亮并默认聚焦，用户改过的字段立即变绿；入账后由上层给 5 秒撤销条。
struct CaptureConfirmSheet: View {
    let draft: CaptureDraft
    var onCommitted: (CaptureWriter.CommitOutcome) -> Void
    /// 点「保存，再记一笔」时：入账成功后打开空白记账面板继续记，不打断连续录入。
    var onCommittedAndContinue: ((CaptureWriter.CommitOutcome) -> Void)? = nil

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var accounts: [Account]
    @Query private var categories: [Category]
    @Query private var books: [Book]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var amountText: String
    @State private var type: TxnType
    @State private var payee: String
    @State private var occurredAt: Date
    @State private var categoryId: UUID?
    @State private var accountId: UUID?
    @State private var note: String
    @State private var confidence: FieldConfidences
    @State private var errorMessage: String?
    @State private var showRawText = false
    @State private var isSaving = false
    @State private var rememberRuleToggle = false
    @State private var rememberRuleManuallySet = false
    /// 低置信但无法用键盘焦点表达的字段（分类/账户/日期）：用高亮框 + 滚动定位提示核对。
    @State private var highlightedField: CaptureField?
    @FocusState private var focused: CaptureField?

    init(
        draft: CaptureDraft,
        onCommitted: @escaping (CaptureWriter.CommitOutcome) -> Void,
        onCommittedAndContinue: ((CaptureWriter.CommitOutcome) -> Void)? = nil
    ) {
        self.draft = draft
        self.onCommitted = onCommitted
        self.onCommittedAndContinue = onCommittedAndContinue
        _amountText = State(initialValue: Self.editableAmount(draft.amountMinor))
        _type = State(initialValue: draft.type == .income ? .income : .expense)
        _payee = State(initialValue: draft.payee ?? "")
        _occurredAt = State(initialValue: draft.occurredAt ?? draft.createdAt)
        _categoryId = State(initialValue: draft.categoryId)
        _accountId = State(initialValue: draft.accountId)
        _note = State(initialValue: draft.note ?? "")
        _confidence = State(initialValue: draft.confidence)
        // 非键盘焦点字段（分类/账户/日期）的高亮在首帧就确定，不再等 0.35s 的 asyncAfter：
        // 用户打开确认卡立即看到该核对哪一项，预览截图也不再因定时器先后而有时亮有时不亮。
        let target = draft.focusField
        let usesKeyboardFocus: Bool
        switch target {
        case .amount: usesKeyboardFocus = !draft.hasValidAmount
        case .payee: usesKeyboardFocus = draft.confidence.score(.payee) < 0.6
        default: usesKeyboardFocus = false
        }
        _highlightedField = State(initialValue: usesKeyboardFocus ? nil : target)
    }

    private var targetBookId: UUID? {
        BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
    }

    private var kind: CategoryKind { type == .income ? .income : .expense }

    private var kindCategories: [Category] {
        categories
            .filter {
                $0.deletedAt == nil && !$0.isArchived && $0.kind == kind
                    && (targetBookId == nil || $0.bookId == targetBookId)
            }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var activeAccounts: [Account] {
        AccountOrdering.forPicker(accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem
                && (targetBookId == nil || $0.bookId == targetBookId)
        })
    }

    private var selectedCategoryName: String? {
        categoryId.flatMap { id in kindCategories.first(where: { $0.id == id })?.name }
    }

    private var selectedAccountName: String? {
        accountId.flatMap { id in activeAccounts.first(where: { $0.id == id })?.name }
    }

    private var canonicalPayeeKeyword: String? {
        RuleHubStore.canonicalKeyword(payee)
    }

    private var canOfferRememberRule: Bool {
        type != .transfer && canonicalPayeeKeyword != nil
    }

    private var rememberRuleBinding: Binding<Bool> {
        Binding(
            get: { rememberRuleToggle },
            set: { newValue in
                rememberRuleManuallySet = true
                rememberRuleToggle = newValue
                Haptics.selection()
            }
        )
    }

    private func defaultRememberRule(for selectedCategoryId: UUID?) -> Bool {
        guard canOfferRememberRule, let selectedCategoryId else { return false }
        // 用户改过分类（与草稿原判断不同）且商户关键词有效时默认开；与原判断一致默认关不打扰。
        return selectedCategoryId != draft.categoryId
    }

    @ViewBuilder
    private var rememberRuleSection: some View {
        if canOfferRememberRule {
            VStack(alignment: .leading, spacing: 4) {
                Text("自动分类规则")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                Toggle(isOn: rememberRuleBinding) {
                    Text("记住「\(canonicalPayeeKeyword ?? "")」自动归此分类")
                        .font(Theme.Fonts.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .tint(Theme.accent)
                .frame(minHeight: 44)
                .accessibilityLabel("记住分类规则")
                .accessibilityIdentifier("capture.rememberRule")

                if rememberRuleToggle {
                    Text("只用于以后识别，不会偷偷改动已确认的历史账")
                        .font(Theme.Fonts.micro)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.s)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .id("rememberRuleCard")
        }
    }

    var body: some View {
        ScrollView {
            // 双操作底栏（确认入账 + 保存，再记一笔）占首屏底部，卡片间距用 s，
            // 保证「查看原文」在首屏完整露出、不藏在按钮后面。
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                header

                fieldBox(.amount, label: "金额") {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("¥")
                            .font(Theme.Fonts.amountL)
                            .foregroundStyle(Theme.textSecondary)
                        TextField("0.00", text: $amountText)
                            .keyboardType(.decimalPad)
                            .font(Theme.Fonts.amountL)
                            .monospacedDigit()
                            .focused($focused, equals: .amount)
                            .onChange(of: amountText) { _, _ in
                                confidence.set(.amount, 1.0)
                                errorMessage = nil
                            }
                            .accessibilityLabel("金额")
                        Picker("类型", selection: $type) {
                            Text("支出").tag(TxnType.expense)
                            Text("收入").tag(TxnType.income)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityLabel("收支类型")
                        .frame(width: 128)
                        .onChange(of: type) { _, _ in
                            if let id = categoryId, !kindCategories.contains(where: { $0.id == id }) {
                                categoryId = nil
                                confidence.set(.category, 0)
                            }
                            confidence.set(.amount, 1.0)
                        }
                    }
                    .frame(minHeight: 44)
                }

                fieldBox(.payee, label: "商家 / 对方") {
                    TextField("选填，例如 星巴克", text: $payee)
                        .font(.system(size: 16))
                        .frame(minHeight: 44)
                        .focused($focused, equals: .payee)
                        .onChange(of: payee) { _, _ in confidence.set(.payee, 1.0) }
                        .accessibilityLabel("商家")
                }

                fieldBox(.category, label: "分类") {
                    Menu {
                        if let lastId = CaptureDefaults.lastCategoryId,
                           let last = kindCategories.first(where: { $0.id == lastId }) {
                            Section("上次使用") {
                                Button(last.name) {
                                    categoryId = last.id
                                    confidence.set(.category, 1.0)
                                    Haptics.selection()
                                }
                            }
                        }
                        ForEach(kindCategories, id: \.id) { category in
                            Button(category.name) {
                                categoryId = category.id
                                confidence.set(.category, 1.0)
                                Haptics.selection()
                            }
                        }
                    } label: {
                        HStack {
                            Text(selectedCategoryName ?? "选择分类")
                                .font(.system(size: 16))
                                .foregroundStyle(selectedCategoryName == nil ? Theme.textSecondary : Color.primary)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption)
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(selectedCategoryName.map { "分类 \($0)" } ?? "选择分类")
                }

                rememberRuleSection

                fieldBox(.account, label: "账户") {
                    Menu {
                        if let lastId = CaptureDefaults.lastAccountId,
                           let last = activeAccounts.first(where: { $0.id == lastId }) {
                            Section("上次使用") {
                                Button(last.name) {
                                    accountId = last.id
                                    confidence.set(.account, 1.0)
                                    Haptics.selection()
                                }
                            }
                        }
                        ForEach(activeAccounts, id: \.id) { account in
                            Button(account.name) {
                                accountId = account.id
                                confidence.set(.account, 1.0)
                                Haptics.selection()
                            }
                        }
                    } label: {
                        HStack {
                            Text(selectedAccountName ?? "选择账户")
                                .font(Theme.Fonts.rowTitle)
                                .foregroundStyle(selectedAccountName == nil ? Theme.textSecondary : Color.primary)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption)
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(selectedAccountName.map { "账户 \($0)" } ?? "选择账户")
                }

                fieldBox(.date, label: "日期") {
                    HStack(spacing: Theme.Spacing.s) {
                        ForEach(quickDays, id: \.offset) { item in
                            let selected = Calendar.current.isDate(occurredAt, inSameDayAs: item.date)
                            Button {
                                occurredAt = item.date
                                confidence.set(.date, 1.0)
                                Haptics.selection()
                            } label: {
                                Text(item.title)
                                    .font(Theme.Fonts.footnoteStrong)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundStyle(selected ? Color.white : Color.primary)
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 44)
                                    .background(
                                        selected ? AnyShapeStyle(Theme.accentSolid) : AnyShapeStyle(Theme.cardBackground),
                                        in: Capsule()
                                    )
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                        DatePicker("日期", selection: $occurredAt, displayedComponents: .date)
                            .labelsHidden()
                            .accessibilityLabel("记账日期")
                            .environment(\.locale, Locale(identifier: "zh_CN"))
                            .onChange(of: occurredAt) { _, _ in confidence.set(.date, 1.0) }
                    }
                }

                fieldBox(nil, label: "备注（选填）") {
                    TextField("比如：和同事午饭", text: $note)
                        .font(Theme.Fonts.rowTitle)
                        .frame(minHeight: 44)
                        .accessibilityLabel("备注")
                }

                if let evidence = draft.evidenceSummary, !evidence.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                        Text(evidence)
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 4)
                    .accessibilityLabel("识别依据：\(evidence)")
                }

                if !draft.warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(draft.warnings, id: \.self) { warning in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "info.circle")
                                    .font(.caption)
                                    .foregroundStyle(Theme.warning)
                                Text(warning)
                                    .font(Theme.Fonts.small)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                }

                if let rawText = draft.rawText, !rawText.isEmpty {
                    DisclosureGroup(isExpanded: $showRawText) {
                        Text(rawText)
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    } label: {
                        Text("查看原文")
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .padding(.horizontal, 4)
                    .tint(Theme.textSecondary)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(Theme.danger)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.xl)
        }
        .background(Theme.pageBackground)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 2) {
                Button { save(continueAfter: false) } label: {
                    Text("确认入账")
                        .font(Theme.Fonts.cardTitle)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(Theme.accentSolid, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                        .primaryActionLip()
                }
                .buttonStyle(PressableStyle())
                .disabled(isSaving)
                .accessibilityLabel("确认入账")
                .accessibilityHint("保存这笔并关闭确认卡")

                if let onCommittedAndContinue {
                    Button {
                        Haptics.tap()
                        save(continueAfter: true)
                    } label: {
                        Text("保存，再记一笔")
                            .font(Theme.Fonts.bodyStrong)
                            .foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isSaving)
                    .accessibilityLabel("保存，再记一笔")
                    .accessibilityHint("保存这笔后打开空白记账面板继续记")
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.s)
            .padding(.bottom, 2)
            .background(Theme.pageBackground.opacity(0.96))
        }
        .onChange(of: categoryId) { _, newValue in
            guard !rememberRuleManuallySet else { return }
            rememberRuleToggle = defaultRememberRule(for: newValue)
        }
        .onChange(of: payee) { _, _ in
            if !canOfferRememberRule { rememberRuleToggle = false }
        }
        .onAppear {
            if accountId == nil {
                accountId = activeAccounts.first?.id
                if accountId != nil { confidence.set(.account, 0.5) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                let target = draft.focusField
                switch target {
                case .amount where !draft.hasValidAmount:
                    focused = .amount
                case .payee where confidence.score(.payee) < 0.6:
                    focused = .payee
                default:
                    // 分类 / 账户 / 日期等 Menu、DatePicker 无法直接接收键盘焦点：
                    // 用 2pt 高亮框（首帧已由 init 设置）+ VoiceOver 播报把注意力落到最低置信字段。
                    UIAccessibility.post(notification: .announcement, argument: "请核对\(target.displayName)")
                }
            }
        }
    }

    // MARK: - 组件

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("确认入账")
                        .font(Theme.Fonts.cardTitle)
                        .foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        LedgerBadge(text: draft.source.displayName, tint: Theme.accent)
                        Text(draft.source.privacyNote)
                            .font(Theme.Fonts.micro)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                LedgerIconButton(systemName: "xmark", label: "关闭") {
                    Haptics.tap()
                    dismiss()
                }
            }
        }
        .padding(.bottom, 2)
    }

    private func fieldBox<Content: View>(_ field: CaptureField?, label: String, @ViewBuilder content: () -> Content) -> some View {
        let level: FieldConfidenceLevel = field.map { FieldConfidence.level(for: confidence.score($0)) } ?? .high
        let showsConfidence = field != nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if showsConfidence {
                    Circle()
                        .fill(tint(for: level))
                        .frame(width: 6, height: 6)
                }
                Text(label)
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                if showsConfidence && level == .medium {
                    Text("请核对")
                        .font(Theme.Fonts.micro)
                        .foregroundStyle(Theme.warning)
                } else if showsConfidence && level == .low {
                    Text(field == .account && accountId != nil ? "请核对" : "没认出")
                        .font(Theme.Fonts.micro)
                        .foregroundStyle(Theme.danger)
                }
                Spacer()
            }
            content()
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        .id(field?.rawValue ?? "note")
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                .strokeBorder(
                    highlightedField == field && field != nil
                        ? tint(for: level).opacity(0.9)
                        : (!showsConfidence || level == .high ? Color.clear : tint(for: level).opacity(0.5)),
                    lineWidth: highlightedField == field && field != nil ? 2 : 1
                )
        )
    }

    private func tint(for level: FieldConfidenceLevel) -> Color {
        switch level {
        case .high: return Theme.income
        case .medium: return Theme.warning
        case .low: return Theme.danger
        }
    }

    private var quickDays: [(title: String, offset: Int, date: Date)] {
        let calendar = AppCalendar.gregorian
        let today = calendar.startOfDay(for: Date())
        return [
            ("今天", 0, today),
            ("昨天", -1, calendar.date(byAdding: .day, value: -1, to: today) ?? today),
            ("前天", -2, calendar.date(byAdding: .day, value: -2, to: today) ?? today)
        ]
    }

    // MARK: - 写入

    private func save(continueAfter: Bool = false) {
        guard !isSaving else { return }
        isSaving = true
        guard let minor = Money.parse(amountText), minor > 0 else {
            errorMessage = "请填写大于 0 的金额。"
            isSaving = false
            Haptics.warning()
            return
        }
        guard let bookId = targetBookId else {
            errorMessage = "没有可用的账本。"
            isSaving = false
            Haptics.warning()
            return
        }
        guard let accountId = accountId ?? activeAccounts.first?.id else {
            errorMessage = "还没有可用账户，请先到「资产」页添加一个账户。"
            isSaving = false
            Haptics.warning()
            return
        }

        var final = draft
        final.amountMinor = minor
        final.type = type == .income ? .income : .expense
        let trimmedPayee = payee.trimmingCharacters(in: .whitespacesAndNewlines)
        final.payee = trimmedPayee.isEmpty ? nil : trimmedPayee
        final.occurredAt = occurredAt
        final.categoryId = categoryId
        final.accountId = accountId
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        final.note = trimmedNote.isEmpty ? nil : trimmedNote
        final.confidence = confidence
        final.confidence.set(.amount, 1.0)

        do {
            // 先写规则到内存（save: false），再调 commit：由 commit 内那一次 PersistenceGuard.save 原子落盘，
            // commit 失败 rollback 时规则与流水一起回滚，绝不留下半截状态。
            if rememberRuleToggle, let targetCategoryId = final.categoryId,
               let keyword = RuleHubStore.canonicalKeyword(final.payee ?? payee) {
                _ = try? RuleHubStore.rememberRule(
                    context: context,
                    keyword: keyword,
                    categoryId: targetCategoryId,
                    kind: kind,
                    bookId: bookId,
                    asUserConfirmed: true,
                    save: false
                )
            }
            let outcome = try CaptureWriter.commit(
                final,
                context: context,
                bookId: bookId,
                accounts: accounts,
                categories: categories,
                fallbackAccountId: CaptureDefaults.lastAccountId,
                explicitlyConfirmedCategory: true,
                // 确认卡保存只负责锁定本笔已确认分类（nil 分类 commit 内不上锁）；
                // 写规则严格只由上面 rememberRuleToggle 开关触发（已写用户确认层规则），开关关闭绝不偷学。
                learnRule: false
            )
            CaptureDefaults.lastAccountId = accountId
            if let categoryId = final.categoryId, final.type != .income {
                CaptureDefaults.lastCategoryId = categoryId
            }
            if continueAfter, let onCommittedAndContinue {
                onCommittedAndContinue(outcome)
            } else {
                onCommitted(outcome)
            }
            dismiss()
        } catch {
            isSaving = false
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Haptics.warning()
        }
    }

    private static func editableAmount(_ minor: Int64?) -> String {
        guard let minor else { return "" }
        if minor % 100 == 0 { return String(minor / 100) }
        return String(format: "%.2f", Double(minor) / 100.0)
    }
}
