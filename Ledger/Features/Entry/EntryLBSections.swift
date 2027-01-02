import SwiftUI
import SwiftData

/// EntrySheet L-B 拆出的自包含子视图（通过参数 / Binding / 回调与主面板通信，不跨文件访问 private 成员）。

enum EntryAccountFormat {
    /// 账户余额文案：资产显示「余额 ¥x」，负债按欠款显示，避免「余额 ¥-1,200」这种别扭写法。
    static func balanceCaption(_ account: Account) -> String {
        let balance = account.cachedBalanceMinor
        if account.type.isLiability {
            return balance < 0 ? "欠款 \(Money.format(-balance))" : "余额 \(Money.format(balance))"
        }
        return "余额 \(Money.format(balance))"
    }
}

// MARK: - 账户选择弹层（原搜索 / 频率排序 / 分组 / 余额说明 / 选中勾逻辑完整保留）

struct EntryAccountPickerSheet: View {
    let accounts: [Account]
    @Binding var selectedAccountId: UUID?

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var filtered: [Account] {
        AccountUsageService.filterAccounts(accounts, keyword: search)
    }

    private var groups: [(title: String, accounts: [Account])] {
        AccountUsageService.pickerGroups(filtered)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: Theme.Spacing.m) {
                    Text("选择账户")
                        .font(Theme.Fonts.sectionTitle)
                    Spacer()
                    LedgerIconButton(systemName: "xmark", label: "关闭账户选择") {
                        search = ""
                        dismiss()
                    }
                }
                .padding(.horizontal, Theme.Spacing.l)
                .frame(height: 56)

                searchBar

                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        if filtered.isEmpty {
                            emptyState
                        } else {
                            Text("按使用频率排序，点一下即选")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal, Theme.Spacing.xs)

                            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                                groupCard(group)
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

    private var searchBar: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            TextField("搜索账户", text: $search)
                .font(Theme.Fonts.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.textTertiary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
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
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
        )
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.bottom, Theme.Spacing.s)
    }

    private var emptyState: some View {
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
    }

    private func groupCard(_ group: (title: String, accounts: [Account])) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            Text(group.title)
                .font(Theme.Fonts.smallStrong)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, Theme.Spacing.xs)

            VStack(spacing: 0) {
                ForEach(Array(group.accounts.enumerated()), id: \.element.id) { index, account in
                    Button {
                        selectedAccountId = account.id
                        search = ""
                        Haptics.selection()
                        dismiss()
                    } label: {
                        row(account)
                    }
                    .buttonStyle(PressableStyle())
                    if index < group.accounts.count - 1 {
                        LedgerHairline(leading: 60, trailing: Theme.Spacing.m)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .cardStyle()
        }
    }

    private func row(_ account: Account) -> some View {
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
            Text(EntryAccountFormat.balanceCaption(account))
                .font(Theme.Fonts.small)
                .monospacedDigit()
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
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
}

// MARK: - 日期轻量弹层

struct EntryDatePickerSheet: View {
    @Binding var occurredAt: Date
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            HStack {
                Text("记账日期")
                    .font(Theme.Fonts.sectionTitle)
                    .foregroundStyle(.primary)
                Spacer()
                Button("完成") { dismiss() }
                    .font(Theme.Fonts.bodyStrong)
                    .foregroundStyle(Theme.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.m)

            HStack(spacing: Theme.Spacing.s) {
                quickPill("今天", daysAgo: 0)
                quickPill("昨天", daysAgo: 1)
                quickPill("前天", daysAgo: 2)
            }
            .padding(.horizontal, Theme.Spacing.l)

            DatePicker("日期", selection: $occurredAt, in: ...Date(), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .dynamicTypeSize(.medium ... .xxLarge)
                .padding(.horizontal, Theme.Spacing.l)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Theme.pageBackground.ignoresSafeArea() }
        .presentationDetents([.height(440), .medium])
        .presentationDragIndicator(.visible)
    }

    private func quickPill(_ title: String, daysAgo: Int) -> some View {
        let target = AppCalendar.gregorian.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        let selected = AppCalendar.isSameDay(occurredAt, target)
        return Button {
            occurredAt = target
            Haptics.selection()
        } label: {
            Text(title)
                .font(Theme.Fonts.bodyStrong)
                .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background(selected ? Theme.accentSoft : Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                        .strokeBorder(selected ? Theme.accent.opacity(0.4) : Theme.hairline, lineWidth: 0.8)
                }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 转账账户选择区

struct EntryTransferAccountsSection: View {
    let accounts: [Account]
    @Binding var selectedAccountId: UUID?
    @Binding var counterAccountId: UUID?

    @State private var pickingFrom = false
    @State private var pickingTo = false

    private var transferTargets: [Account] {
        accounts.filter { $0.id != selectedAccountId }
    }

    private var fromAccount: Account? {
        accounts.first { $0.id == selectedAccountId }
    }

    private var toAccount: Account? {
        accounts.first { $0.id == counterAccountId }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: Theme.Spacing.m) {
                accountCard(title: "转出账户", account: fromAccount) { pickingFrom = true }

                HStack(spacing: Theme.Spacing.m) {
                    LedgerHairline()
                    Button {
                        let oldFrom = selectedAccountId
                        selectedAccountId = counterAccountId ?? transferTargets.first?.id
                        counterAccountId = oldFrom ?? transferTargets.first(where: { $0.id != selectedAccountId })?.id
                        ensureValidPair()
                        Haptics.selection()
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 44, height: 44)
                            .background(Theme.accentSoft, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("交换转出与转入账户")
                    LedgerHairline()
                }
                .padding(.horizontal, Theme.Spacing.xl)

                accountCard(title: "转入账户", account: toAccount) { pickingTo = true }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.top, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.l)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $pickingFrom) {
            EntryAccountPickerSheet(accounts: accounts, selectedAccountId: $selectedAccountId)
        }
        .sheet(isPresented: $pickingTo) {
            EntryAccountPickerSheet(accounts: transferTargets, selectedAccountId: $counterAccountId)
        }
        .onChange(of: selectedAccountId) { _, _ in ensureValidPair() }
    }

    private func ensureValidPair() {
        if counterAccountId == nil || counterAccountId == selectedAccountId {
            counterAccountId = transferTargets.first?.id
        }
    }

    private func subtitle(for account: Account) -> String {
        var parts: [String] = [account.type.displayName]
        if let tail = account.cardTail, !tail.isEmpty { parts.append("尾号 \(tail)") }
        return parts.joined(separator: " · ")
    }

    private func accountCard(title: String, account: Account?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.m) {
                if let account {
                    BankMarkView(
                        bankId: account.bankId,
                        fallbackEmoji: account.iconEmoji,
                        fallbackColorHex: account.colorHex,
                        accountType: account.type,
                        size: 40
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(account.displayName)
                            .font(Theme.Fonts.rowTitleStrong)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(subtitle(for: account))
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                } else {
                    Circle()
                        .fill(Theme.subtleBackground)
                        .frame(width: 40, height: 40)
                    Text("选择账户")
                        .font(Theme.Fonts.rowTitleStrong)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: Theme.Spacing.s)
                if let account {
                    Text(EntryAccountFormat.balanceCaption(account))
                        .font(Theme.Fonts.footnoteStrong)
                        .foregroundStyle(Theme.textSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, Theme.Spacing.l)
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(title)
    }
}

// MARK: - OCR 未建卡提示横幅

struct EntryDetectedPaymentBanner: View {
    let detected: DetectedPaymentMethod
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "creditcard")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text("识别到付款方式：\(detected.displayName)")
                    .font(Theme.Fonts.footnoteStrong)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("账户里还没有这张卡，可添加或点右上账户块改选")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Spacing.xs)
            Button("添加", action: onAdd)
            .font(Theme.Fonts.smallStrong)
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 44)
            .background(Theme.accentSoft, in: Capsule())
            .contentShape(Rectangle())
            .buttonStyle(.plain)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, 2)
        .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, 4)
    }
}

// MARK: - 分类格（居中标签防溢出 + 长按改名称/改图标）

struct EntryCategoryCell: View {
    let category: Category
    let isSelected: Bool
    let onSelect: () -> Void
    let onRename: () -> Void
    let onEditIcon: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 4) {
                CategoryIconView(category: category, size: 36)
                Text(category.name)
                    .font(isSelected ? Theme.Fonts.smallStrong : Theme.Fonts.small)
                    .dynamicTypeSize(.medium ... .xxxLarge)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .foregroundStyle(isSelected ? Theme.accent : Color.primary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, 2)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .frame(minHeight: 62, alignment: .center)
            .background(
                isSelected ? Theme.accentSoft : Color.clear,
                in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(isSelected ? Theme.accent.opacity(0.5) : Color.clear, lineWidth: isSelected ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(category.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            Button(action: onRename) {
                Label("改名称", systemImage: "pencil")
            }
            Button(action: onEditIcon) {
                Label("改图标", systemImage: "face.smiling")
            }
        }
    }
}

// MARK: - 长按分类「改图标」轻量面板（写 iconEmoji，线条模式提供一键切 Emoji 查看）

struct EntryCategoryIconSheet: View {
    let category: Category

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @AppStorage(CategoryIcon.styleKey) private var iconStyleRaw = IconStyle.symbol.rawValue

    private let emojiOptions = [
        "🍜", "☕", "🥡", "🥬", "🍎", "🍰", "🍷", "🚇", "🚕", "🚌",
        "⛽", "🅿️", "🛍️", "👕", "💄", "💻", "🧻", "🔨", "🏠", "🏢",
        "💡", "📶", "📱", "🎮", "🎬", "🏃", "💊", "💉", "🩺", "🛡️",
        "📚", "📖", "🎁", "✈️", "🏨", "🐱", "🔔", "🏦", "🧾", "📎",
        "📊", "📦", "💰", "🏆", "🎊", "💼", "📈", "💹", "🧧", "↩️"
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("修改「\(category.name)」图标", mode: .sheet)

                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                        HStack(spacing: Theme.Spacing.m) {
                            CategoryIconView(category: category, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(category.name)
                                    .font(Theme.Fonts.cardTitle)
                                    .foregroundStyle(.primary)
                                Text("点选下方 Emoji 立即保存")
                                    .font(Theme.Fonts.small)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer(minLength: 0)
                        }

                        if iconStyleRaw == IconStyle.symbol.rawValue {
                            Text("当前显示线条图标；选 Emoji 后可点下方按钮切换查看")
                                .font(Theme.Fonts.footnote)
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 8), spacing: Theme.Spacing.xs) {
                            ForEach(emojiOptions, id: \.self) { item in
                                emojiButton(item)
                            }
                        }

                        if iconStyleRaw == IconStyle.symbol.rawValue {
                            Button {
                                iconStyleRaw = IconStyle.emoji.rawValue
                                Haptics.selection()
                            } label: {
                                Label("切换为 Emoji 风格查看", systemImage: "face.smiling")
                                    .font(Theme.Fonts.bodyStrong)
                                    .foregroundStyle(Theme.accent)
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: 44)
                                    .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                                            .strokeBorder(Theme.hairline, lineWidth: 0.5)
                                    }
                            }
                            .buttonStyle(PressableStyle())
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.s)
                    .padding(.bottom, Theme.Spacing.xl)
                }
            }
            .background { Theme.pageBackground.ignoresSafeArea() }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func emojiButton(_ item: String) -> some View {
        let selected = category.iconEmoji == item
        return Button {
            category.iconEmoji = item
            category.updatedAt = Date()
            guard PersistenceGuard.save(context, "记一笔修改分类图标") else { return }
            Haptics.selection()
            dismiss()
        } label: {
            Text(item)
                .font(.system(size: 22))
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background(
                    selected ? Theme.accentSoft : Color.clear,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("图标 \(item)")
    }
}
