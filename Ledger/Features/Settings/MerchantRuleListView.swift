import SwiftUI
import SwiftData

/// 自动分类规则管理页（M3-B）：查看用户确认层与学习层规则，支持开关、编辑、软删、回放影响提示与应用到未确认流水。
struct MerchantRuleListView: View {
    @Environment(\.modelContext) private var context
    @Query private var rules: [MerchantRule]
    @Query private var categories: [Category]
    @Query private var books: [Book]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var editorConfig: RuleEditorConfig?
    @State private var deleteTarget: MerchantRule?
    @State private var showDeleteConfirm = false
    @State private var showApplyConfirm = false
    @State private var resultMessage = ""
    @State private var showResultAlert = false

    private struct RuleEditorConfig: Identifiable {
        let id = UUID()
        let rule: MerchantRule?
        let initialKind: CategoryKind
        let initialCategoryId: UUID?
    }

    private var targetBookId: UUID? {
        if let rawId = UUID(uuidString: currentBookRaw) { return rawId }
        if let scoped = BookScope.currentId { return scoped }
        return books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
    }

    private var categoryById: [UUID: Category] {
        Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// 当前账本未软删规则：用户确认层在前、学习层在后，同层按更新时间倒序。
    private var liveRules: [MerchantRule] {
        rules.filter { rule in
            guard rule.deletedAt == nil else { return false }
            if let rb = rule.bookId {
                return BookScope.matches(rb, raw: currentBookRaw)
            }
            guard let targetBookId else { return true }
            if let cat = categoryById[rule.categoryId] { return cat.bookId == targetBookId }
            return true
        }
        .sorted { lhs, rhs in
            let lUser = lhs.kindRaw == RuleLayer.userConfirmed.rawValue
            let rUser = rhs.kindRaw == RuleLayer.userConfirmed.rawValue
            if lUser != rUser { return lUser }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    private func isCategoryUsable(_ rule: MerchantRule) -> Bool {
        guard let cat = categoryById[rule.categoryId] else { return false }
        return cat.deletedAt == nil && !cat.isArchived
    }

    private func categoryName(for rule: MerchantRule) -> String {
        guard let cat = categoryById[rule.categoryId], cat.deletedAt == nil else {
            return "分类已删除"
        }
        return cat.name
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("自动分类规则", mode: .push) {
                Button {
                    openNewRule()
                } label: {
                    Text("＋")
                        .font(.system(size: 17, weight: .semibold))
                }
                .ledgerHeaderCapsule()
                .accessibilityLabel("新增分类规则")
                .accessibilityIdentifier("merchantRules.add")
            }
            content
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .alert("删除这条分类规则？", isPresented: $showDeleteConfirm) {
            Button("删除", role: .destructive) { confirmDelete() }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("删除后不再用于以后的新账识别；已经记好的流水不受影响。")
        }
        .alert("应用到未确认流水？", isPresented: $showApplyConfirm) {
            Button("确定") { applyToUnlockedHistory() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将把启用的规则应用到所有未手动确认的历史流水，确定吗？已手动确认分类的流水不会被改动。")
        }
        .alert("规则提示", isPresented: $showResultAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text(resultMessage)
        }
        .sheet(item: $editorConfig) { config in
            MerchantRuleEditSheet(
                rule: config.rule,
                initialKind: config.initialKind,
                initialCategoryId: config.initialCategoryId,
                defaultBookId: targetBookId
            )
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                infoCard
                if liveRules.isEmpty {
                    emptyCard
                } else {
                    rulesList
                }
                applyCard
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.xl)
        }
    }

    private var infoCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("学习规则如何工作")
                .font(Theme.Fonts.sectionLabel)
                .foregroundStyle(Theme.textSecondary)
            Text("优先级：手动确认 > 学习 > 内置词库。")
                .font(Theme.Fonts.small)
                .foregroundStyle(.primary)
            Text("规则只用于以后识别新账，不会偷偷改动已确认的历史流水。记账确认时改分类，可顺手打开「记住规则」沉淀一条手动确认规则。")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(padding: Theme.Spacing.m)
    }

    private var emptyCard: some View {
        VStack(spacing: Theme.Spacing.m) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 64, height: 64)
                .background(Theme.subtleBackground, in: Circle())
            Text("还没有记住的规则")
                .font(Theme.Fonts.cardTitle)
                .foregroundStyle(.primary)
            Text("记账确认时打开「记住规则」，或点右上角「＋」在下面手动添加一条。")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Spacing.l)
        .cardStyle(padding: Theme.Spacing.m)
    }

    private var rulesList: some View {
        VStack(spacing: Theme.Spacing.s) {
            ForEach(liveRules, id: \.id) { rule in
                ruleCard(rule)
            }
        }
    }

    private func ruleCard(_ rule: MerchantRule) -> some View {
        let usable = isCategoryUsable(rule)
        let isUserLayer = rule.kindRaw == RuleLayer.userConfirmed.rawValue
        return HStack(alignment: .center, spacing: Theme.Spacing.s) {
            Button {
                openEditor(for: rule)
            } label: {
                HStack(alignment: .center, spacing: Theme.Spacing.m) {
                    CategoryIconView(category: categoryById[rule.categoryId], size: 38)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: Theme.Spacing.s) {
                            Text(rule.payeeKey)
                                .font(Theme.Fonts.rowTitle.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Text(isUserLayer ? "手动确认" : "学习")
                                .font(Theme.Fonts.micro)
                                .foregroundStyle(isUserLayer ? Theme.accent : Theme.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    isUserLayer ? AnyShapeStyle(Theme.accentSoft) : AnyShapeStyle(Theme.subtleBackground),
                                    in: Capsule()
                                )
                        }
                        Text("→ \(categoryName(for: rule)) · 命中 \(rule.hitCount) 次")
                            .font(Theme.Fonts.small)
                            .foregroundStyle(usable ? Theme.textSecondary : Theme.danger)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!usable)
            .accessibilityLabel("\(rule.payeeKey)，\(categoryName(for: rule))，\(isUserLayer ? "手动确认" : "学习")")

            Toggle("", isOn: Binding(
                get: { rule.isEnabled },
                set: { newValue in
                    rule.isEnabled = newValue
                    rule.updatedAt = Date()
                    if PersistenceGuard.save(context, "切换分类规则开关") {
                        Haptics.selection()
                    }
                }
            ))
            .labelsHidden()
            .tint(Theme.accent)
            .frame(minHeight: 44)
            .disabled(!usable)
            .accessibilityLabel("启用规则 \(rule.payeeKey)")

            Button {
                deleteTarget = rule
                showDeleteConfirm = true
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(Theme.danger)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除规则 \(rule.payeeKey)")
        }
        .padding(.leading, Theme.Spacing.m)
        .padding(.trailing, Theme.Spacing.xs)
        .padding(.vertical, Theme.Spacing.s)
        .cardStyle()
    }

    private var applyCard: some View {
        Button {
            Haptics.tap()
            showApplyConfirm = true
        } label: {
            HStack(spacing: Theme.Spacing.m) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("应用到未确认流水")
                        .font(Theme.Fonts.rowTitle)
                        .foregroundStyle(Theme.accent)
                    Text("只重算未手动确认分类的历史流水，已锁定的账不动")
                        .font(Theme.Fonts.micro)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .cardStyle(padding: Theme.Spacing.m)
        .accessibilityIdentifier("merchantRules.applyToHistory")
    }

    // MARK: - 动作

    private func openNewRule() {
        Haptics.tap()
        let firstCat = categories
            .filter { $0.deletedAt == nil && !$0.isArchived && $0.kind == .expense && (targetBookId == nil || $0.bookId == targetBookId) }
            .sorted { $0.sortOrder < $1.sortOrder }
            .first
        editorConfig = RuleEditorConfig(
            rule: nil,
            initialKind: .expense,
            initialCategoryId: firstCat?.id
        )
    }

    private func openEditor(for rule: MerchantRule) {
        Haptics.tap()
        let cat = categoryById[rule.categoryId]
        editorConfig = RuleEditorConfig(
            rule: rule,
            initialKind: cat?.kind ?? .expense,
            initialCategoryId: rule.categoryId
        )
    }

    private func confirmDelete() {
        guard let target = deleteTarget else { return }
        deleteTarget = nil
        target.deletedAt = Date()
        target.updatedAt = Date()
        guard PersistenceGuard.save(context, "删除自动分类规则") else {
            resultMessage = "删除失败，已回滚，请重试。"
            showResultAlert = true
            return
        }
        Haptics.warning()
    }

    private func applyToUnlockedHistory() {
        guard let bookId = targetBookId else {
            resultMessage = "没有可用账本。"
            showResultAlert = true
            return
        }
        do {
            let count = try RuleHubStore.applyEnabledRulesToUnlockedHistory(context: context, bookId: bookId)
            resultMessage = "已更新 \(count) 笔流水分类"
        } catch {
            resultMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        showResultAlert = true
    }
}

/// 新增 / 编辑分类规则 Sheet：自带纸面内联顶栏（全文件只保留主页面一处 LedgerPushHeader）。
private struct MerchantRuleEditSheet: View {
    let rule: MerchantRule?
    let initialKind: CategoryKind
    let initialCategoryId: UUID?
    let defaultBookId: UUID?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var categories: [Category]

    @State private var keywordText: String
    @State private var selectedCategoryId: UUID?
    @State private var kind: CategoryKind
    @State private var layerRaw: String
    @State private var isEnabled: Bool
    @State private var errorMessage: String?
    @State private var pendingImpactMessage = ""
    @State private var pendingSave: RuleSavePayload?
    @State private var showImpactConfirm = false

    private struct RuleSavePayload {
        let keyword: String
        let categoryId: UUID
        let kind: CategoryKind
        let bookId: UUID
    }

    init(rule: MerchantRule?, initialKind: CategoryKind, initialCategoryId: UUID?, defaultBookId: UUID?) {
        self.rule = rule
        self.initialKind = initialKind
        self.initialCategoryId = initialCategoryId
        self.defaultBookId = defaultBookId
        _keywordText = State(initialValue: rule?.payeeKey ?? "")
        _selectedCategoryId = State(initialValue: rule?.categoryId ?? initialCategoryId)
        _kind = State(initialValue: initialKind)
        _layerRaw = State(initialValue: rule?.kindRaw == RuleLayer.userConfirmed.rawValue
            ? RuleLayer.userConfirmed.rawValue
            : (rule == nil ? RuleLayer.userConfirmed.rawValue : RuleLayer.learned.rawValue))
        _isEnabled = State(initialValue: rule?.isEnabled ?? true)
    }

    private var kindCategories: [Category] {
        categories
            .filter { $0.deletedAt == nil && !$0.isArchived && $0.kind == kind && (defaultBookId == nil || $0.bookId == defaultBookId) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var selectedCategoryName: String? {
        guard let id = selectedCategoryId else { return nil }
        return kindCategories.first(where: { $0.id == id })?.name
            ?? categories.first(where: { $0.id == id })?.name
    }

    private var canonicalKeyword: String? {
        RuleHubStore.canonicalKeyword(keywordText)
    }

    private var canSave: Bool {
        canonicalKeyword != nil && selectedCategoryId != nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: Theme.Spacing.m) {
                    Button("取消") { dismiss() }
                        .font(Theme.Fonts.rowTitle)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    Spacer(minLength: 0)
                    Text(rule == nil ? "新增分类规则" : "编辑分类规则")
                        .font(Theme.Fonts.cardTitle)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Button {
                        attemptSave()
                    } label: {
                        Text("保存")
                            .font(Theme.Fonts.rowTitle)
                    }
                    .ledgerHeaderCapsule(enabled: canSave)
                    .disabled(!canSave)
                }
                .padding(.horizontal, Theme.Spacing.l)
                .frame(minHeight: 56)
                .background(Theme.pageBackground)

                LedgerHairline()

                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            Text("商户关键词")
                                .font(Theme.Fonts.sectionLabel)
                                .foregroundStyle(Theme.textSecondary)
                            TextField("例如 星巴克、地铁", text: $keywordText)
                                .font(Theme.Fonts.rowTitle)
                                .padding(.horizontal, Theme.Spacing.m)
                                .frame(minHeight: 48)
                                .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                                .accessibilityLabel("规则关键词")
                            if canonicalKeyword == nil {
                                Text("关键词需至少 2 个字；不能是「支付」「转账」「其他」等宽泛词或纯数字。")
                                    .font(Theme.Fonts.small)
                                    .foregroundStyle(Theme.danger)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            Text("收支方向")
                                .font(Theme.Fonts.sectionLabel)
                                .foregroundStyle(Theme.textSecondary)
                            LedgerSegmentedControl(
                                options: [
                                    LedgerSegmentedOption(value: CategoryKind.expense, title: "支出"),
                                    LedgerSegmentedOption(value: CategoryKind.income, title: "收入")
                                ],
                                selection: $kind
                            )
                        }

                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            Text("目标分类")
                                .font(Theme.Fonts.sectionLabel)
                                .foregroundStyle(Theme.textSecondary)
                            Menu {
                                ForEach(kindCategories, id: \.id) { category in
                                    Button(category.name) {
                                        selectedCategoryId = category.id
                                        Haptics.selection()
                                    }
                                }
                            } label: {
                                HStack {
                                    Text(selectedCategoryName ?? "请选择分类")
                                        .font(Theme.Fonts.rowTitle)
                                        .foregroundStyle(selectedCategoryName == nil ? Theme.danger : Color.primary)
                                    Spacer()
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption)
                                        .foregroundStyle(Theme.textTertiary)
                                }
                                .padding(.horizontal, Theme.Spacing.m)
                                .frame(minHeight: 48)
                                .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .accessibilityLabel("目标分类")
                        }

                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            Text("规则层级")
                                .font(Theme.Fonts.sectionLabel)
                                .foregroundStyle(Theme.textSecondary)
                            LedgerSegmentedControl(
                                options: [
                                    LedgerSegmentedOption(value: RuleLayer.userConfirmed.rawValue, title: "手动确认"),
                                    LedgerSegmentedOption(value: RuleLayer.learned.rawValue, title: "学习")
                                ],
                                selection: $layerRaw
                            )
                            Text("手动确认层优先于学习层；同层内匹配关键词更长的规则优先。")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                        }

                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            Toggle("启用这条规则", isOn: $isEnabled)
                                .font(Theme.Fonts.rowTitle)
                                .tint(Theme.accent)
                                .frame(minHeight: 44)
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(Theme.Spacing.l)
                }
            }
            .background(Theme.pageBackground)
            .onChange(of: kind) { _, _ in
                if let id = selectedCategoryId, kindCategories.contains(where: { $0.id == id }) {
                    return
                }
                selectedCategoryId = kindCategories.first?.id
            }
            .alert("确认保存规则？", isPresented: $showImpactConfirm) {
                Button("确认保存") {
                    if let pendingSave {
                        performSave(pendingSave)
                    }
                    pendingSave = nil
                }
                Button("取消", role: .cancel) { pendingSave = nil }
            } message: {
                Text(pendingImpactMessage)
            }
        }
    }

    private func attemptSave() {
        guard let keyword = canonicalKeyword else {
            errorMessage = "关键词不合法：至少 2 个字，且不能是宽泛词或纯数字。"
            return
        }
        guard let categoryId = selectedCategoryId,
              let targetCat = categories.first(where: { $0.id == categoryId && $0.deletedAt == nil && !$0.isArchived && $0.kind == kind }) else {
            errorMessage = "请选择有效的目标分类。"
            return
        }
        let bookId = rule?.bookId ?? defaultBookId ?? targetCat.bookId
        let impact = RuleHubStore.previewImpact(
            context: context,
            keyword: keyword,
            targetCategoryId: categoryId,
            kind: kind,
            bookId: bookId
        )
        let payload = RuleSavePayload(keyword: keyword, categoryId: categoryId, kind: kind, bookId: bookId)
        if impact.lockedConflicts > 0 || impact.autoWouldChange > 0 {
            pendingImpactMessage = "此规则将影响 \(impact.autoWouldChange) 笔未确认历史账的识别（不回改），与 \(impact.lockedConflicts) 笔已确认账分类不同（已保护不动）。确定保存这条规则用于以后识别吗？"
            pendingSave = payload
            showImpactConfirm = true
        } else {
            performSave(payload)
        }
    }

    private func performSave(_ payload: RuleSavePayload) {
        errorMessage = nil
        let target: MerchantRule
        let allRules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        let allCategories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let kindByCategoryId = Dictionary(allCategories.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        let editingId = rule?.id

        // 查重必须同时按收支方向 kind 过滤（不同方向允许各自存在一条同关键词规则），编辑时排除自身 id 防误并其它规则。
        let duplicate = allRules.first { candidate -> Bool in
            guard candidate.deletedAt == nil else { return false }
            if let editingId, candidate.id == editingId { return false }
            guard candidate.payeeKey.lowercased() == payload.keyword.lowercased(),
                  (candidate.bookId == payload.bookId || candidate.bookId == nil) else { return false }
            if let candidateKind = kindByCategoryId[candidate.categoryId] {
                return candidateKind == payload.kind
            }
            return candidate.categoryId == payload.categoryId
        }

        if let duplicate {
            target = duplicate
        } else if let rule {
            target = rule
        } else {
            let created = MerchantRule(
                payeeKey: payload.keyword,
                categoryId: payload.categoryId,
                bookId: payload.bookId,
                kindRaw: layerRaw,
                isEnabled: isEnabled
            )
            context.insert(created)
            target = created
        }

        target.payeeKey = payload.keyword
        target.categoryId = payload.categoryId
        target.kindRaw = layerRaw
        target.isEnabled = isEnabled
        if target.bookId == nil {
            target.bookId = payload.bookId
        }
        target.updatedAt = Date()

        guard PersistenceGuard.save(context, "保存自动分类规则") else {
            errorMessage = "保存失败，已回滚，请重试。"
            Haptics.warning()
            return
        }
        Haptics.selection()
        dismiss()
    }
}
