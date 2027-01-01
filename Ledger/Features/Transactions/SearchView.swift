import SwiftUI
import SwiftData

struct SearchView: View {
    @Query(
        filter: #Predicate<Txn> { $0.deletedAt == nil },
        sort: \Txn.occurredAt,
        order: .reverse
    ) private var allTxns: [Txn]
    @Query private var categories: [Category]
    @Query private var accounts: [Account]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var criteria = TxnSearchCriteria()
    /// 最近搜索词（本机 UserDefaults，最多 6 条）
    @State private var recentKeywords = SearchHistory.load()
    /// 保存下来的搜索（本机 UserDefaults，最多 8 条）
    @State private var savedSearches = SavedSearchStore.load()
    /// 分类筛选改为带 CategoryIconView 的选择列表，跟随 Emoji / 线条图标设置。
    @State private var showCategoryPicker = false

    private var results: [Txn] {
        let categoryMap = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0.name) })
        let accountMap = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.displayName) })
        let matched = allTxns.filter { txn in
            guard BookScope.matches(txn.bookId, raw: currentBookRaw) else { return false }
            return criteria.matches(
                txn,
                categoryName: txn.categoryId.flatMap { categoryMap[$0] },
                accountName: accountMap[txn.accountId]
            )
        }
        return Self.stableOrdered(matched)
    }

    /// 搜索结果确定性排序：发生时间倒序；同一时刻按创建时间倒序，最后用 id 兜底，
    /// 避免 SwiftData 对同时间条目返回顺序不稳定导致列表与截图抖动。
    static func stableOrdered(_ txns: [Txn]) -> [Txn] {
        TxnOrdering.newestFirst(txns)
    }

    /// 统一截断口径：列表、分组和汇总都只看前 200 笔，避免「列表 200、汇总全量」自相矛盾。
    private static let displayLimit = 200

    private var shownResults: [Txn] {
        Array(results.prefix(Self.displayLimit))
    }

    /// 搜索结果按日分组：同一天一笔一笔连读，比一长条平铺好扫。
    private var grouped: [SearchDayGroup] {
        let calendar = AppCalendar.gregorian
        var order: [Date] = []
        var buckets: [Date: [Txn]] = [:]
        for txn in shownResults {
            let day = calendar.startOfDay(for: txn.occurredAt)
            if buckets[day] == nil {
                buckets[day] = []
                order.append(day)
            }
            buckets[day]?.append(txn)
        }
        return order.map { day in
            let txns = buckets[day] ?? []
            // 与顶部汇总及其「已按退款冲减」说明保持同一口径：不含报销差额补记、退款按日冲减。
            let gross = txns
                .filter { $0.type == .expense && $0.source != .reimbursement && $0.deletedAt == nil }
                .reduce(Int64(0)) { $0 + $1.amountMinor }
            let refund = txns
                .filter { RefundService.isRefund($0) && $0.deletedAt == nil }
                .reduce(Int64(0)) { $0 + $1.amountMinor }
            let expense = RefundService.netExpense(expenseMinor: gross, refundMinor: refund)
            return SearchDayGroup(day: day, txns: txns, expenseMinor: expense)
        }
    }

    private var refundTotal: Int64 {
        shownResults.filter { RefundService.isRefund($0) }.reduce(Int64(0)) { $0 + $1.amountMinor }
    }

    private var expenseTotal: Int64 {
        let gross = shownResults.filter { $0.type == .expense && $0.source != .reimbursement }.reduce(Int64(0)) { $0 + $1.amountMinor }
        return RefundService.netExpense(expenseMinor: gross, refundMinor: refundTotal)
    }

    private var incomeTotal: Int64 {
        shownResults
            .filter { $0.type == .income && !RefundService.isRefund($0) }
            .reduce(Int64(0)) { $0 + $1.amountMinor }
    }

    var body: some View {
        VStack(spacing: 0) {
            LedgerPushHeader("搜索", mode: .push) {
                savedMenu
            }
            searchBar
            List {
            if savedSearches.isEmpty == false && criteria.isActive == false {
                Section {
                    savedRow
                        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                        .listRowBackground(Color.clear)
                }
            }

            if recentKeywords.isEmpty == false && criteria.keyword.isEmpty {
                Section {
                    recentRow
                        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                        .listRowBackground(Color.clear)
                }
            }

            Section {
                filters
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .listRowBackground(Color.clear)
            }

            Section {
                HStack {
                    Text(results.count > Self.displayLimit ? "仅显示前 \(Self.displayLimit) / 共 \(results.count) 笔（汇总按前 \(Self.displayLimit) 笔）" : "\(results.count) 笔")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text("支出 \(Money.format(expenseTotal)) · 收入 \(Money.format(incomeTotal))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textSecondary)
                }
                if refundTotal > 0 {
                    Text("已按退款冲减 \(Money.format(refundTotal))")
                        .font(.caption2)
                        .foregroundStyle(Theme.income)
                }
            }

            if results.isEmpty {
                Section {
                    Text(criteria.isActive ? "没有匹配的记录" : "输入关键词，或点上面的筛选项")
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            ForEach(grouped, id: \.day) { group in
                Section {
                    ForEach(group.txns, id: \.id) { txn in
                        NavigationLink {
                            TxnDetailView(txn: txn)
                                .hidesLedgerTabBarOnPush()
                        } label: {
                            row(txn)
                        }
                    }
                } header: {
                    HStack(spacing: Theme.Spacing.xs) {
                        Text(AppCalendar.dayTitle(group.day)).font(.caption).foregroundStyle(Theme.textSecondary)
                        Text("·").font(.caption2).foregroundStyle(Theme.textTertiary)
                        Text("\(group.count) 笔").font(.caption2).foregroundStyle(Theme.textTertiary)
                        if group.expenseMinor > 0 {
                            Text("· 支出 \(Money.format(group.expenseMinor))")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                    .textCase(nil)
                }
            }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .ledgerTabBarClearance()
        }
        .background(Theme.pageBackground)
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showCategoryPicker) {
            NavigationStack {
                CategorySelectionList(
                    title: "筛选分类",
                    categories: pickableCategories,
                    selection: $criteria.categoryId,
                    noneTitle: "全部分类",
                    headerMode: .sheet
                )
            }
        }
    }

    // MARK: - 保存的搜索

    /// 顶栏下方的自绘纸面搜索框：系统导航栏隐藏后不再依赖 navigationBar 搜索抽屉，保证首屏始终可见可输入。
    private var searchBar: some View {
        HStack(spacing: Theme.Spacing.s) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            TextField("备注、商家、分类、账户或金额", text: $criteria.keyword)
                .font(.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit {
                    recentKeywords = SearchHistory.record(criteria.keyword)
                }
            if !criteria.keyword.isEmpty {
                Button {
                    criteria.keyword = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.textTertiary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索词")
            }
        }
        .padding(.horizontal, Theme.Spacing.m)
        .frame(minHeight: 44)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
        )
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.xs)
        .background(Theme.pageBackground)
    }

    /// 右上角菜单：保存当前条件 / 点回已保存的条件 / 删掉不要的。
    private var savedMenu: some View {
        Menu {
            Button {
                let search = SavedSearch(criteria: criteria)
                savedSearches = SavedSearchStore.adding(search, to: savedSearches)
                SavedSearchStore.save(savedSearches)
                Haptics.success()
            } label: {
                Label("保存当前筛选", systemImage: "bookmark")
            }
            .disabled(!criteria.isActive)

            if savedSearches.isEmpty == false {
                Divider()
                ForEach(savedSearches) { search in
                    Button(search.name) { applySaved(search) }
                }
                Divider()
                Menu("删除已保存") {
                    ForEach(savedSearches) { search in
                        Button(search.name, role: .destructive) {
                            savedSearches = SavedSearchStore.remove(search.id, from: savedSearches)
                            SavedSearchStore.save(savedSearches)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "bookmark")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(criteria.isActive || savedSearches.isEmpty == false ? Theme.accent : Color.primary)
                .frame(width: 44, height: 44)
                .background(Theme.controlBackground, in: Circle())
                .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("保存的搜索")
    }

    private func applySaved(_ search: SavedSearch) {
        search.apply(to: &criteria)
        Haptics.selection()
    }

    /// 已保存的条件排在最近搜索上面，点一下就回到那套筛选。
    private var savedRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.xs) {
                ForEach(savedSearches) { search in
                    Button { applySaved(search) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "bookmark.fill").font(.system(size: 11))
                            Text(search.name).font(.caption).lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Theme.accentSoft, in: Capsule())
                        .foregroundStyle(Theme.accent)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("删除这条", role: .destructive) {
                            savedSearches = SavedSearchStore.remove(search.id, from: savedSearches)
                            SavedSearchStore.save(savedSearches)
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    /// 最近搜索：点一下就回填关键词，长按可删。
    private var recentRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption)
                    .foregroundStyle(Theme.textSecondary)

                ForEach(recentKeywords, id: \.self) { keyword in
                    Button {
                        criteria.keyword = keyword
                        Haptics.selection()
                    } label: {
                        Text(keyword)
                            .font(.caption)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Theme.subtleBackground, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("删除这条", role: .destructive) {
                            recentKeywords = SearchHistory.remove(keyword)
                        }
                    }
                }

                Button("清空") {
                    SearchHistory.clear()
                    recentKeywords = []
                }
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - 筛选

    /// 分类筛选弹层用的候选：只保留当前账本里可用的一级分类，按种子顺序排列。
    private var pickableCategories: [Category] {
        categories
            .filter { $0.deletedAt == nil && !$0.isArchived && BookScope.matches($0.bookId, raw: currentBookRaw) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.xs) {
                Menu {
                    Button("全部类型") { criteria.types = [] }
                    ForEach([TxnType.expense, .income, .transfer, .adjustment], id: \.self) { type in
                        Button(type.displayName) { criteria.types = [type] }
                    }
                } label: {
                    chip(typeLabel, active: !criteria.types.isEmpty)
                }

                Menu {
                    Button("全部账户") { criteria.accountId = nil }
                    ForEach(AccountOrdering.forPicker(accounts.filter { $0.deletedAt == nil && !$0.isSystem && BookScope.matches($0.bookId, raw: currentBookRaw) }), id: \.id) { account in
                        Button(account.displayName) { criteria.accountId = account.id }
                    }
                } label: {
                    chip(accountLabel, active: criteria.accountId != nil)
                }

                Button {
                    showCategoryPicker = true
                } label: {
                    chip(categoryLabel, active: criteria.categoryId != nil)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("筛选项：分类，当前 \(categoryLabel)")

                Menu {
                    Button("全部金额") { criteria.minAmountMinor = nil; criteria.maxAmountMinor = nil }
                    Button("100 元以下") { criteria.minAmountMinor = nil; criteria.maxAmountMinor = 10_000 }
                    Button("100 – 500 元") { criteria.minAmountMinor = 10_000; criteria.maxAmountMinor = 50_000 }
                    Button("500 – 2000 元") { criteria.minAmountMinor = 50_000; criteria.maxAmountMinor = 200_000 }
                    Button("2000 元以上") { criteria.minAmountMinor = 200_000; criteria.maxAmountMinor = nil }
                } label: {
                    chip(amountLabel, active: criteria.minAmountMinor != nil || criteria.maxAmountMinor != nil)
                }

                Menu {
                    ForEach(SearchDateScope.allCases) { scope in
                        Button(scope.displayName) { criteria.dateScope = scope }
                    }
                } label: {
                    chip(criteria.dateScope.displayName, active: criteria.dateScope != .all)
                }

                Button {
                    criteria.onlyReimbursable.toggle()
                } label: {
                    chip("可报销", active: criteria.onlyReimbursable)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(criteria.onlyReimbursable ? .isSelected : [])
                .accessibilityValue(criteria.onlyReimbursable ? "已开启" : "未开启")

                Button {
                    criteria.onlyRefunds.toggle()
                } label: {
                    chip("退款", active: criteria.onlyRefunds)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(criteria.onlyRefunds ? .isSelected : [])
                .accessibilityValue(criteria.onlyRefunds ? "已开启" : "未开启")

                if criteria.isActive {
                    Button {
                        criteria = TxnSearchCriteria()
                    } label: {
                        chip("清空", active: false)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private var typeLabel: String {
        guard let type = criteria.types.first else { return "全部类型" }
        return type.displayName
    }

    private var accountLabel: String {
        guard let accountId = criteria.accountId,
              let account = accounts.first(where: { $0.id == accountId }) else {
            return "全部账户"
        }
        return account.name
    }

    private var categoryLabel: String {
        guard let categoryId = criteria.categoryId,
              let category = categories.first(where: { $0.id == categoryId }) else {
            return "全部分类"
        }
        return category.name
    }

    private var amountLabel: String {
        let min = criteria.minAmountMinor
        let max = criteria.maxAmountMinor
        switch (min, max) {
        case (nil, nil): return "全部金额"
        case (nil, 10_000): return "100 元以下"
        case (10_000, 50_000): return "100 – 500 元"
        case (50_000, 200_000): return "500 – 2000 元"
        case (200_000, nil): return "2000 元以上"
        default:
            if let min, let max { return "\(Money.format(min)) – \(Money.format(max))" }
            if let min { return "≥ \(Money.format(min))" }
            if let max { return "≤ \(Money.format(max))" }
            return "全部金额"
        }
    }

    private func chip(_ title: String, active: Bool) -> some View {
        Text(title)
            .font(.caption.weight(active ? .semibold : .regular))
            .padding(.horizontal, Theme.Spacing.s)
            .padding(.vertical, 6)
            .background(active ? Theme.accentSoft : Theme.subtleBackground, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? Theme.accent.opacity(0.45) : Theme.divider, lineWidth: 0.5))
            .foregroundStyle(active ? Theme.accent : .primary)
            // 视觉仍是小胶囊，命中区扩到 44pt（审查 P1：筛选 chip 仅约 28pt）。
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private func row(_ txn: Txn) -> some View {
        let category = categories.first { $0.id == txn.categoryId }
        let account = accounts.first { $0.id == txn.accountId }
        let sign = txn.type == .income ? "+" : (txn.type == .expense ? "-" : "")

        return HStack(spacing: Theme.Spacing.m) {
            CategoryIconView(category: category, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(category?.name ?? txn.type.displayName)
                        .font(.subheadline)
                        .lineLimit(1)
                    if txn.isRefund {
                        Text("退款")
                            .font(Theme.Fonts.micro)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.income.opacity(0.14), in: Capsule())
                            .foregroundStyle(Theme.income)
                    }
                }
                Text("\(DateFormatter.ledgerShort.string(from: txn.occurredAt)) · \(account?.displayName ?? "—")\(txn.note.map { " · \($0)" } ?? "")")
                    .font(.caption2)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(sign + Money.format(Money.absMinor(txn.amountMinor)))
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(txn.type == .income ? Theme.income : .primary)
        }
    }
}

/// 搜索结果的按日分组。
private struct SearchDayGroup: Identifiable {
    let day: Date
    let txns: [Txn]
    let expenseMinor: Int64

    var id: Date { day }
    var count: Int { txns.count }
}
