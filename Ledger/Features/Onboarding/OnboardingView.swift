import SwiftUI
import SwiftData

/// 首次使用引导。非强制：每一步都能跳过，跳过也不会再弹。
struct OnboardingView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var books: [Book]
    @Query private var accounts: [Account]

    @AppStorage("onboarding.completed") private var completed = false

    @State private var step = 0
    @State private var selectedPresets: Set<String> = []
    @State private var presetCreatedIds: Set<UUID> = []
    @State private var billDay = 5
    @State private var dueDay = 25
    @State private var showAddAccount = false
    @State private var showBatchSheet = false
    @State private var balanceInputs: [UUID: String] = [:]
    @State private var creditDueDays: [UUID: Int] = [:]
    @State private var creditBillDays: [UUID: Int] = [:]
    @State private var creditBillTouched: Set<UUID> = []

    private struct Preset: Identifiable {
        let id: String
        let name: String
        let emoji: String
        let type: AccountType
        let bankId: String
    }

    private let presets: [Preset] = [
        Preset(id: "现金", name: "现金", emoji: "💵", type: .cash, bankId: "cash"),
        Preset(id: "储蓄卡", name: "储蓄卡", emoji: "🏦", type: .debit, bankId: "other"),
        Preset(id: "信用卡", name: "信用卡", emoji: "💳", type: .credit, bankId: "other"),
        Preset(id: "微信", name: "微信钱包", emoji: "💬", type: .ewallet, bankId: "wechat"),
        Preset(id: "支付宝", name: "支付宝余额", emoji: "🅰️", type: .ewallet, bankId: "alipay"),
        Preset(id: "花呗", name: "花呗", emoji: "🌸", type: .bnpl, bankId: "huabei")
    ]

    private var creditAccounts: [Account] {
        setupAccounts.filter { $0.type.isCreditLike }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader(
                    "开始使用",
                    mode: .sheet,
                    closeIdentifier: "onboarding.close",
                    onLeading: { finishOnboarding() }
                ) {
                    Button("跳过") { finishOnboarding() }
                        .buttonStyle(.plain)
                        .accessibilityLabel("跳过")
                        .ledgerHeaderCapsule(tint: Theme.textSecondary)
                }

                ProgressView(value: Double(step + 1), total: 4)
                    .padding(.horizontal, Theme.Spacing.xl)
                    .padding(.top, Theme.Spacing.s)

                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                        switch step {
                        case 0: welcome
                        case 1: accountPicker
                        case 2: batchAccountStep
                        default: accountSetupWithCredit
                        }
                    }
                    .padding(Theme.Spacing.xl)
                }

                bottomBar
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showAddAccount) {
                AccountEditView(account: nil)
            }
            .sheet(isPresented: $showBatchSheet) {
                AccountBatchSetupSheet()
            }
        }
    }

    // MARK: - 步骤

    private var welcome: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            LedgerIconBadge(systemImage: "sparkles", size: 72)
                .padding(.top, Theme.Spacing.xl)
            Text("先把账，\n记得刚刚好。")
                .font(.system(size: 34, weight: .bold))
                .tracking(-0.5)
            Text("记账最难的不是记，是「账对不上」。先把账户和余额设对，后面才省心。")
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.textSecondary)
                .lineSpacing(4)

            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                bullet("1", "选几个常用账户")
                bullet("2", "可选：语音或文字批量建账")
                bullet("3", "核对当前余额与信用卡周期")
                bullet("4", "每一步都可以跳过或稍后再设")
            }
            .padding(Theme.Spacing.l)
            .cardStyle(radius: 20)

            Label("所有数据只存在这台手机上，随时可以导出备份。", systemImage: "lock.shield")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private var accountPicker: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("你平时用哪些账户？")
                .font(.title3.weight(.semibold))
            Text("勾选后自动创建，之后可以随时改名或删除。")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: Theme.Spacing.s) {
                ForEach(presets) { preset in
                    presetCell(preset)
                }
            }
        }
    }

    /// 可选第 3 屏：批量建账与校准入口；可直接跳过，也可稍后在「管理账户」里再进。
    private var batchAccountStep: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            HStack(spacing: Theme.Spacing.s) {
                Text("可选步骤")
                    .font(Theme.Fonts.smallStrong)
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, Theme.Spacing.s)
                    .padding(.vertical, 4)
                    .background(
                        Theme.accentSoft,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    )
            }
            Text("批量建账与校准")
                .font(.title3.weight(.semibold))
            Text("支持多行文字粘贴或本机语音，每张卡单独识别尾号与还款日。")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                Haptics.tap()
                showBatchSheet = true
            } label: {
                Label("批量建账 / 校准", systemImage: "rectangle.stack.badge.plus")
                    .font(Theme.Fonts.cardTitle)
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 52)
                    .background(
                        Theme.accentSoft,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                            .strokeBorder(Theme.accent.opacity(0.35), lineWidth: 0.5)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("onboarding.batchSetup")

            if !setupAccounts.isEmpty {
                Text("当前 \(setupAccounts.count) 个普通账户，下一步核对余额与还款日")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func batchTipRow(_ title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.s) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.Fonts.bodyStrong)
                Text(detail)
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var accountSetup: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text("补一下余额")
                .font(.title3.weight(.semibold))
            Text("现在填好，之后记账余额才准。账户名也可以在这里改。")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)

            ForEach(setupAccounts, id: \.id) { account in
                VStack(spacing: 8) {
                    HStack(spacing: Theme.Spacing.s) {
                        BankMarkView(
                            bankId: account.bankId,
                            fallbackEmoji: account.iconEmoji,
                            fallbackColorHex: account.colorHex,
                            accountType: account.type,
                            size: 28
                        )
                        TextField("账户名", text: nameBinding(account))
                            .textFieldStyle(.roundedBorder)
                        if let tail = account.cardTail, !tail.isEmpty {
                            Text("尾号 \(tail)")
                                .font(Theme.Fonts.smallStrong)
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Theme.accentSoft, in: Capsule())
                                .fixedSize()
                        }
                    }
                    HStack {
                        Text(account.type.isLiability ? "当前欠款" : "期初余额")
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.textSecondary)
                        TextField("0.00", text: balanceBinding(account))
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .padding(Theme.Spacing.m)
                .cardStyle(radius: 12)
            }

            Button {
                showAddAccount = true
            } label: {
                Label("添加其他账户", systemImage: "plus.circle")
                    .font(.subheadline)
            }
        }
        .onAppear(perform: initializeBalanceInputs)
    }

    private var currentBookIdForSetup: UUID? {
        BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
    }

    private var setupAccounts: [Account] {
        // 按 id 去重 + 限定当前账本 + (sortOrder, createdAt, name) 稳定排序：
        // 根治 @Query 瞬态重复元素导致 ForEach 渲染两张同内容卡片、以及 sortOrder 并列时列表乱序跳动。
        let scopeBook = currentBookIdForSetup
        var seen = Set<UUID>()
        return accounts
            .filter { $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && (scopeBook == nil || $0.bookId == scopeBook) }
            .filter { seen.insert($0.id).inserted }
            .sorted { lhs, rhs in
                if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.name < rhs.name
            }
    }

    private func nameBinding(_ account: Account) -> Binding<String> {
        Binding(
            get: { account.name },
            set: { value in
                account.name = value
                account.updatedAt = Date()
                PersistenceGuard.save(context, "初始化引导数据")
            }
        )
    }

    private func balanceBinding(_ account: Account) -> Binding<String> {
        Binding(
            get: {
                balanceInputs[account.id]
                    ?? Money.rawText(BalanceService.inputBalance(account.openingBalanceMinor, accountType: account.type))
            },
            set: { balanceInputs[account.id] = $0 }
        )
    }

    private func initializeBalanceInputs() {
        for account in setupAccounts where balanceInputs[account.id] == nil {
            balanceInputs[account.id] = Money.rawText(
                BalanceService.inputBalance(account.openingBalanceMinor, accountType: account.type)
            )
        }
    }

    private func persistBalances() {
        initializeBalanceInputs()
        for account in setupAccounts {
            guard let text = balanceInputs[account.id], let input = Money.parse(text) else { continue }
            let signed = BalanceService.signedBalance(fromActualInput: input, accountType: account.type)
            account.openingBalanceMinor = signed
            account.updatedAt = Date()
        }
        // 缓存余额按全量流水重算；读流水失败时宁可保留原缓存，也不拿空数组清掉余额（D19/H11）。
        if let allTxns = BalanceService.fetchAllTransactions(context) {
            BalanceService.refreshAll(accounts: setupAccounts, transactions: allTxns)
        }
        PersistenceGuard.save(context, "初始化引导数据")
    }

    /// 第 4 屏合并「补余额 + 信用卡账单周期」：可在前一步批量建账后在此微调期初，信用卡周期可跳过。
    private var accountSetupWithCredit: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            accountSetup
            creditSettings
        }
    }

    private var creditSettings: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("信用卡账单周期（可跳过）")
                .font(.title3.weight(.semibold))
            Text(creditAccounts.isEmpty ? "你还没有信用卡账户，这一步可以跳过。" : "设置后会自动计算本期账单与还款日，并在到期前提醒你。")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)

            if !creditAccounts.isEmpty {
                VStack(spacing: Theme.Spacing.m) {
                    ForEach(creditAccounts, id: \.id) { account in
                        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                            Text(account.displayName)
                                .font(Theme.Fonts.smallStrong)
                                .foregroundStyle(.primary)
                            Stepper("还款日：每月 \(dueDayValue(account)) 日", value: dueDayBinding(account), in: 1...31)
                            Stepper("账单日：每月 \(billDayValue(account)) 日（可选）", value: billDayBinding(account), in: 1...31)
                            if account.billDay == nil && !creditBillTouched.contains(account.id) {
                                Text("未设账单日也能用：只按上方还款日提醒，不会瞎猜出账日；点一下「账单日」加减即启用账单周期。")
                                    .font(Theme.Fonts.micro)
                                    .foregroundStyle(Theme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(Theme.Spacing.s)
                        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    }
                }
                .padding(Theme.Spacing.m)
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
            }
        }
        .padding(.top, Theme.Spacing.s)
    }

    private func dueDayValue(_ account: Account) -> Int {
        creditDueDays[account.id] ?? account.dueDay ?? dueDay
    }

    private func dueDayBinding(_ account: Account) -> Binding<Int> {
        Binding(
            get: { dueDayValue(account) },
            set: { value in creditDueDays[account.id] = value }
        )
    }

    private func billDayValue(_ account: Account) -> Int {
        creditBillDays[account.id] ?? account.billDay ?? billDay
    }

    private func billDayBinding(_ account: Account) -> Binding<Int> {
        Binding(
            get: { billDayValue(account) },
            set: { value in
                creditBillDays[account.id] = value
                creditBillTouched.insert(account.id)
            }
        )
    }

    private func bullet(_ index: String, _ text: String) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            Text(index)
                .font(.caption2.weight(.bold))
                .frame(width: 20, height: 20)
                .background(Theme.accentSoft, in: Circle())
                .foregroundStyle(Theme.accent)
            Text(text).font(.subheadline)
        }
    }

    private func presetCell(_ preset: Preset) -> some View {
        let selected = selectedPresets.contains(preset.id)
        return Button {
            if selected {
                selectedPresets.remove(preset.id)
            } else {
                selectedPresets.insert(preset.id)
            }
            Haptics.selection()
        } label: {
            HStack(spacing: Theme.Spacing.s) {
                Text(preset.emoji).font(.system(size: 20))
                Text(preset.name).font(.subheadline)
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
            }
            .padding(Theme.Spacing.m)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 底部

    private var bottomBar: some View {
        HStack(spacing: Theme.Spacing.m) {
            if step > 0 {
                Button("上一步") { step -= 1 }
                    .buttonStyle(.bordered)
            }
            Button {
                advance()
            } label: {
                Text(step == 3 ? "开始记账" : "下一步")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(Theme.Spacing.xl)
        .background(Theme.cardBackground)
    }

    private func advance() {
        if step == 1 {
            createAccounts()
            step += 1
            return
        }
        if step == 3 {
            finishOnboarding()
            return
        }
        step += 1
    }

    private func createAccounts() {
        guard let bookId = currentBookIdForSetup ?? (books.first(where: { $0.isDefault }) ?? books.first)?.id else { return }

        // 双向同步本引导创建的预设账户：勾选则补建，取消勾选且是本引导刚建（未产生流水）则移除；文字导入的账户绝不动。
        let activeAccounts = accounts.filter { $0.deletedAt == nil && $0.bookId == bookId }
        let allTxns = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        var existingNames = Set(activeAccounts.map { $0.name })
        for preset in presets where !selectedPresets.contains(preset.id) {
            for acc in activeAccounts where presetCreatedIds.contains(acc.id) && acc.name == preset.name {
                let hasTxns = allTxns.contains { $0.deletedAt == nil && ($0.accountId == acc.id || $0.counterAccountId == acc.id) }
                if !hasTxns {
                    context.delete(acc)
                    presetCreatedIds.remove(acc.id)
                    existingNames.remove(preset.name)
                }
            }
        }
        var order = accounts.count

        for preset in presets where selectedPresets.contains(preset.id) && !existingNames.contains(preset.name) {
            let account = Account(
                bookId: bookId,
                name: preset.name,
                type: preset.type,
                iconEmoji: preset.emoji,
                sortOrder: order
            )
            account.bankId = preset.bankId
            context.insert(account)
            presetCreatedIds.insert(account.id)
            existingNames.insert(preset.name)
            order += 1
        }
        PersistenceGuard.save(context, "初始化引导数据")
    }

    private func finishOnboarding() {
        persistBalances()
        for account in creditAccounts {
            // 每张信用卡写各自的周期；账单日未设置且用户没碰过时不强塞默认 5，防账单日/还款日接近导致错算逾期
            if account.billDay != nil || creditBillTouched.contains(account.id) {
                account.billDay = billDayValue(account)
            }
            if account.dueDay != nil || creditDueDays[account.id] != nil {
                account.dueDay = dueDayValue(account)
            }
            account.updatedAt = Date()
        }
        PersistenceGuard.save(context, "初始化引导数据")
        completed = true
        dismiss()
    }
}
