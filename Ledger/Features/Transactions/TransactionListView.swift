import SwiftUI
import SwiftData
import PhotosUI

struct TransactionListView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    /// 由「今天」首页 push 进来时为 true，顶栏左侧显示返回按钮。
    /// 本页自己不再包 NavigationStack：1.0.524 及之前这里是「栈里套栈」，
    /// 真机上从首页点「全部流水」会先闪回根页、再点直接闪退（见 docs/37）。
    var showsBackButton: Bool = false
    @Query(
        filter: #Predicate<Txn> { $0.deletedAt == nil },
        sort: \Txn.occurredAt,
        order: .reverse
    ) private var allTxns: [Txn]
    @Query private var accounts: [Account]
    @Query private var categories: [Category]
    @Query private var loans: [Loan]
    @Query private var scheduleItems: [LoanScheduleItem]
    @Query private var statements: [Statement]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    @State private var showEntry = false
    @State private var editingTxn: Txn?
    @State private var period = PeriodRange()
    /// 账户筛选：只看某一张卡（转出、转入都算这张卡）。nil = 全部账户。
    @State private var accountFilter: UUID?
    @State private var showSearch = false
    @State private var showCustomRange = false
    @State private var didRestorePeriod = false
    @State private var customStart = Date()
    @State private var customEnd = Date()
    @State private var toast: ToastState?
    @State private var toastAction: (() -> Void)?
    /// 连续删除时累积待撤销记录，撤销一次全部恢复，避免第一笔永久丢失。
    @State private var deletedBuffer: [Txn] = []
    @State private var cachedSnapshot: Snapshot?
    @State private var toastTask: Task<Void, Never>?
    @State private var savedMessage = ""
    @ObservedObject private var undoCenter = UndoCenter.shared
    @State private var screenshotItem: PhotosPickerItem?
    @State private var isScreenshotBusy = false
    /// 导入后批量多选编辑（分类 / 账户 / 备注）
    @State private var isBatchSelecting = false
    @State private var batchSelectedIds: Set<UUID> = []
    @State private var showBatchCategoryPicker = false
    @State private var showBatchAccountPicker = false
    @State private var showBatchNoteEditor = false
    @State private var batchNoteText = ""
    @State private var batchRememberRule = false
    @State private var batchCategoryKind: CategoryKind = .expense
    @State private var batchPickedCategoryId: UUID?
    @State private var batchPickedAccountId: UUID?

    private let initialPeriodOverride: PeriodRange?
    private let previewBatchSeedCount: Int
    @State private var didApplyPreviewBatch = false

    /// 其余存储属性都有默认值，这里显式给出带参 init（成员逐一初始化器因 private 属性不可跨文件使用）。
    init(showsBackButton: Bool = false, initialPeriod: PeriodRange? = nil, previewBatchSeedCount: Int = 0) {
        self.showsBackButton = showsBackButton
        self.initialPeriodOverride = initialPeriod
        self.previewBatchSeedCount = previewBatchSeedCount
        self._period = State(initialValue: initialPeriod ?? PeriodRange())
    }

    private struct ToastState: Equatable {
        let message: String
        let actionTitle: String?
    }

    private struct DueReminder: Identifiable {
        let id: String
        let title: String
        let detail: String
        let days: Int
        let accountId: UUID?
        let loanId: UUID?
    }

    private func bookMatches(_ id: UUID) -> Bool { BookScope.matches(id, raw: currentBookRaw) }

    private var activeTxns: [Txn] { allTxns.filter { bookMatches($0.bookId) } }

    /// 一次 body 里只算一次的派生数据。
    ///
    /// 这些值原来都是 `private var`：`groups`、本期收支、昨日支出、上月支出、退款映射分散在
    /// 概要卡、列表、提醒区里各自重算。1 万笔流水下一轮 body 会把这几种聚合各跑好几遍
    /// （十几万次比较），滚动时就是实实在在的帧时间。现在统一在 `makeSnapshot` 里算一次再传下去，
    /// 与统计页 `StatsView.Snapshot` 同一套做法。
    private struct Snapshot {
        let groups: [TxnGrouping.DayGroup]
        let totals: TxnGrouping.PeriodTotals
        let yesterdayExpenseMinor: Int64
        let previousExpenseMinor: Int64
        let refundedByTxnId: [UUID: Int64]
        let categoriesById: [UUID: Category]
        let accountsById: [UUID: Account]
        let dueReminders: [DueReminder]
        let staleAccounts: [Account]
        let netWorthMinor: Int64
        /// 最近 7 天（含今天）的每日支出，只给概要卡画一根走势条用。
        let recentDaily: [Int64]

        var isEmpty: Bool { groups.isEmpty && dueReminders.isEmpty && staleAccounts.isEmpty }
    }

    private func makeSnapshot() -> Snapshot {
        let live = allTxns.filter { bookMatches($0.bookId) }
        let interval = period.interval()
        let calendar = AppCalendar.gregorian

        var refunded: [UUID: Int64] = [:]
        for txn in live where RefundService.isRefund(txn) {
            if let originalId = txn.refundOfTxnId {
                refunded[originalId, default: 0] += txn.amountMinor
            }
        }

        // 账户筛选只作用于「本页的流水口径」：分组、本期合计、昨日、环比、7 天条都跟着它走，
        // 净资产与到期提醒这类跨账户信息仍然按全量算。
        let scoped = filteredByAccount(live)

        var yesterdayMinor: Int64 = 0
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: Date()) {
            let start = calendar.startOfDay(for: yesterday)
            let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
            yesterdayMinor = TxnGrouping.totals(txns: scoped, interval: DateInterval(start: start, end: end)).expenseMinor
        }

        // 环比只在月视图用到；非月视图不白算一遍上月支出。
        var previousMinor: Int64 = 0
        if period.kind == .month {
            let current = AppCalendar.monthInterval(containing: period.anchor)
            if let previousStart = calendar.date(byAdding: .month, value: -1, to: current.start) {
                previousMinor = TxnGrouping.totals(
                    txns: scoped,
                    interval: DateInterval(start: previousStart, end: current.start)
                ).expenseMinor
            }
        }

        let today = Date()
        var recentDaily: [Int64] = []
        for offset in stride(from: 6, through: 0, by: -1) {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let start = calendar.startOfDay(for: day)
            let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
            recentDaily.append(
                TxnGrouping.totals(txns: scoped, interval: DateInterval(start: start, end: end)).expenseMinor
            )
        }

        return Snapshot(
            groups: TxnGrouping.groups(txns: scoped, interval: interval),
            totals: TxnGrouping.totals(txns: scoped, interval: interval),
            yesterdayExpenseMinor: yesterdayMinor,
            previousExpenseMinor: previousMinor,
            refundedByTxnId: refunded,
            categoriesById: Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            accountsById: Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
            dueReminders: dueReminders(activeTxns: live),
            staleAccounts: staleAccounts(activeTxns: live),
            netWorthMinor: BalanceService.totals(
                accounts: accounts,
                transactions: allTxns,
                bookId: BookScope.currentId
            ).netWorthMinor,
            recentDaily: recentDaily
        )
    }

    /// 只看某个账户（含它作为转出/转入方）的流水。
    private func filteredByAccount(_ items: [Txn]) -> [Txn] {
        TxnGrouping.filter(items, accountId: accountFilter)
    }

    /// 当前筛选的账户（顶部栏与卡片标题用）
    private var filterAccount: Account? {
        guard let accountFilter else { return nil }
        return accounts.first { $0.id == accountFilter }
    }

    /// 超过 30 天没对账、且确实有钱进出的账户
    private func staleAccounts(activeTxns: [Txn]) -> [Account] {
        let threshold = AppCalendar.gregorian.date(byAdding: .day, value: -30, to: Date()) ?? Date()
        let activeAccountIds = Set(
            activeTxns.flatMap { [$0.accountId, $0.counterAccountId].compactMap { $0 } }
        )
        return accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem
                && bookMatches($0.bookId)
                && ($0.lastReconciledAt ?? .distantPast) < threshold
                && (activeAccountIds.contains($0.id) || $0.openingBalanceMinor != 0)
        }
    }

    /// 7 天内要还款的信用卡与贷款
    private func dueReminders(activeTxns: [Txn]) -> [DueReminder] {
        let calendar = AppCalendar.gregorian
        let today = calendar.startOfDay(for: Date())
        var result: [DueReminder] = []

        for account in accounts where account.deletedAt == nil && !account.isArchived && account.type.isCreditLike && bookMatches(account.bookId) {
            guard let billDay = account.billDay, let dueDay = account.dueDay, billDay > 0, dueDay > 0 else { continue }
            let cycle = CreditCardCycle(billDay: billDay, dueDay: dueDay)
            guard let due = cycle.dueDate(reference: Date()) else { continue }
            let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: due)).day ?? 99
            guard days >= 0, days <= 7 else { continue }
            let info = CreditCardBillService.info(for: account, txns: activeTxns, statements: statements)
            let amount = info?.registered?.outstandingMinor ?? info?.estimatedAmountMinor ?? 0
            let dueText = "还款日 \(DateFormatter.ledgerShort.string(from: due))"
            result.append(
                DueReminder(
                    id: "card-\(account.id.uuidString)",
                    title: account.displayName,
                    detail: amount > 0 ? "\(dueText) · \(Money.format(amount))" : dueText,
                    days: days,
                    accountId: account.id,
                    loanId: nil
                )
            )
        }

        let activeLoansById = Dictionary(uniqueKeysWithValues: loans
            .filter { $0.deletedAt == nil && $0.status == .active }
            .map { ($0.id, $0) })
        for item in scheduleItems where item.deletedAt == nil && !item.isPaid {
            guard let loan = activeLoansById[item.loanId] else { continue }
            let days = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: item.dueDate)).day ?? 99
            guard days >= 0, days <= 7 else { continue }
            result.append(
                DueReminder(
                    id: "loan-\(item.id.uuidString)",
                    title: loan.name,
                    detail: "第 \(item.periodIndex) 期 · \(Money.format(item.totalMinor))",
                    days: days,
                    accountId: nil,
                    loanId: loan.id
                )
            )
        }

        return result.sorted { $0.days < $1.days }
    }

    /// 父视图重排时不再重算分组与汇总：命中缓存就直接用。
    /// 缓存键是「期间 + 本账本 + 流水条数与最新写入时间」，任何一笔改动都会让它失效。
    private var snapshotKey: String {
        func stamp<T>(_ items: [T], _ date: (T) -> Date) -> String {
            let sum = items.reduce(0.0) { $0 + date($1).timeIntervalSince1970 }
            return "\(items.count)-\(sum)"
        }
        return [
            period.kind.rawValue,
            "\(Int(period.anchor.timeIntervalSince1970))",
            currentBookRaw,
            stamp(allTxns) { $0.updatedAt },
            stamp(accounts) { $0.updatedAt },
            stamp(categories) { $0.updatedAt },
            stamp(loans) { $0.updatedAt },
            stamp(scheduleItems) { $0.updatedAt },
            stamp(statements) { $0.updatedAt },
            accountFilter?.uuidString ?? "all"
        ].joined(separator: "|")
    }

    var body: some View {
        // 一次 body 只算一份派生数据，下面的子视图全部读这一份；
        // 首次进入还没有缓存时现算，之后由 task 提前算好放进来。
        let snap = cachedSnapshot ?? makeSnapshot()
        // 完全自定义顶部栏，不再使用系统 Toolbar，避免 iOS 给 ToolbarItem 再加一层边框。
        // 这里不再包 NavigationStack：本页由「今天」首页 push 进来，栈里套栈在真机上会
        // 先闪回根页、再点直接闪退（1.0.524 用户实机反馈）；返回按钮改由 topBar 自己画。
        return VStack(spacing: 0) {
            topBar()
            VStack(spacing: 0) {
                homeHeader(snap)
                filterBanner
                contentArea(snap)
            }
        }
            .task(id: snapshotKey) {
                // 快照必须随键变化重算：之前只在首次（缓存为空）算一次，
                // 换月份、换账户筛选都不会生效，表现为「要重启 App 才切换」。
                cachedSnapshot = makeSnapshot()
                if previewBatchSeedCount > 0, !didApplyPreviewBatch {
                    didApplyPreviewBatch = true
                    let candidates = (cachedSnapshot?.groups.flatMap { $0.items } ?? [])
                        .filter { $0.deletedAt == nil && $0.canEditInEntrySheet && $0.type != .transfer }
                    batchSelectedIds = Set(candidates.prefix(previewBatchSeedCount).map(\.id))
                    isBatchSelecting = !batchSelectedIds.isEmpty
                }
            }
            .overlay(alignment: .top) {
                if let toast {
                    HStack(spacing: 8) {
                        Image(systemName: toast.actionTitle == nil ? "checkmark.circle.fill" : "trash.circle.fill")
                            .foregroundStyle(toast.actionTitle == nil ? Theme.income : Theme.warning)
                        Text(toast.message)
                            .font(.subheadline.weight(.medium))
                        if let title = toast.actionTitle {
                            LedgerHairline(axis: .vertical, length: 16)
                            Button(title) {
                                toastAction?()
                                dismissToast()
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, toast.actionTitle == nil ? 10 : 2)
                    .background(Theme.cardBackground, in: Capsule())
                            .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: screenshotItem) { _, item in
                guard let item else { return }
                isScreenshotBusy = true
                Task {
                    defer {
                        isScreenshotBusy = false
                        screenshotItem = nil
                    }
                    let data: Data
                    do {
                        guard let loaded = try await item.loadTransferable(type: Data.self) else {
                            showToast("这张图片读取失败，请换一张重试", duration: 3)
                            return
                        }
                        data = loaded
                    } catch {
                        showToast("图片读取失败：\(error.localizedDescription)", duration: 3)
                        return
                    }
                    guard let draft = await ScreenshotImportService.makeDraft(fromImageData: data) else {
                        showToast("没识别到账单内容，换一张或直接手动记一笔", duration: 3.2)
                        return
                    }
                    ScreenshotImportStore.save(draft)
                }
            }
            .fullScreenCover(isPresented: $showEntry) {
                EntrySheet(
                    onSaved: { message in
                        savedMessage = message
                    },
                    onSavedTxn: { txn in
                        // 刚记完就发现记错的情况很常见：给 5 秒内的一次性撤销。
                        showToast(savedMessage, actionTitle: "撤销", duration: 5) {
                            delete(txn)
                        }
                    }
                )
            }
            .fullScreenCover(item: $editingTxn) { txn in
                EntrySheet(editingTxn: txn, onSaved: { message in
                    showToast(message)
                })
            }
            .sheet(isPresented: $showCustomRange) {
                customRangeSheet
                    .presentationDetents([.height(360)])
            }
            .navigationDestination(isPresented: $showSearch) {
                SearchView()
                    .hidesLedgerTabBarOnPush()
            }
            .safeAreaInset(edge: .bottom) {
                if isBatchSelecting {
                    batchEditToolbar
                }
            }
            .sheet(isPresented: $showBatchCategoryPicker) {
                batchCategorySheet
            }
            .sheet(isPresented: $showBatchAccountPicker) {
                batchAccountSheet
            }
            .sheet(isPresented: $showBatchNoteEditor) {
                batchNoteSheet
            }
            .onAppear {
                if !didRestorePeriod {
                    didRestorePeriod = true
                    if initialPeriodOverride == nil, let saved = PeriodPreference.load() {
                        period = saved
                    }
                }
                customStart = period.customStart ?? AppCalendar.startOfMonth(Date())
                customEnd = period.customEnd ?? Date()
            }
            .onChange(of: period) { _, newValue in
                if initialPeriodOverride == nil {
                    PeriodPreference.save(range: newValue)
                }
            }
            .onChange(of: undoCenter.pending) { _, entry in
                guard let entry, let consumed = undoCenter.consume() else { return }
                presentUndoEntry(consumed)
            }
    }

    // MARK: - 内容区

    /// 有提醒或流水时走列表；整页为空时把空状态垂直居中在剩余空间里。
    /// 上一版把空状态塞在 List 顶部，卡片下面会留一大片空白、视觉重心全部压在屏幕上半部分。
    @ViewBuilder
    private func contentArea(_ snap: Snapshot) -> some View {
        if snap.isEmpty {
            VStack(spacing: 0) {
                Spacer(minLength: Theme.Spacing.xl)
                emptyState
                Spacer(minLength: Theme.Spacing.xxl)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, Theme.Layout.tabBarHeight)
            // 空状态没有 List 提供底色，这里显式铺页面底色，深色下才不会露出系统黑底形成色块。
            .background(Theme.pageBackground)
        } else {
            transactionList(snap)
        }
    }

    private func transactionList(_ snap: Snapshot) -> some View {
        List {
            if !isBatchSelecting, !snap.dueReminders.isEmpty {
                Section {
                    ForEach(snap.dueReminders) { item in
                        NavigationLink {
                            reminderDestination(item)
                                .hidesLedgerTabBarOnPush()
                        } label: {
                            reminderRow(item)
                        }
                    }
                } header: {
                    Text("即将到期")
                }
            }

            if !isBatchSelecting, !snap.staleAccounts.isEmpty {
                Section {
                    NavigationLink {
                        ReconciliationView()
                            .hidesLedgerTabBarOnPush()
                    } label: {
                        HStack(spacing: Theme.Spacing.s) {
                            Image(systemName: "exclamationmark.circle")
                                .foregroundStyle(Theme.warning)
                            Text("有 \(snap.staleAccounts.count) 个账户超过 30 天未对账")
                                .font(.subheadline)
                            Spacer()
                            Text("去对账")
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
            }

            if snap.groups.isEmpty {
                Section {
                    emptyState
                        .listRowBackground(Color.clear)
                }
            } else {
                ForEach(snap.groups) { group in
                    Section {
                        ForEach(group.items, id: \.id) { txn in
                            if isBatchSelecting {
                                Button {
                                    toggleBatchSelection(txn.id)
                                } label: {
                                    HStack(spacing: Theme.Spacing.s) {
                                        Image(systemName: batchSelectedIds.contains(txn.id) ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 21))
                                            .foregroundStyle(batchSelectedIds.contains(txn.id) ? Theme.accent : Theme.textTertiary)
                                        TxnRow(
                                            txn: txn,
                                            category: category(for: txn, snap),
                                            accountName: accountName(for: txn, snap),
                                            refundedMinor: snap.refundedByTxnId[txn.id] ?? 0
                                        )
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            } else {
                                NavigationLink {
                                    TxnDetailView(txn: txn)
                                        .hidesLedgerTabBarOnPush()
                                } label: {
                                    TxnRow(
                                        txn: txn,
                                        category: category(for: txn, snap),
                                        accountName: accountName(for: txn, snap),
                                        refundedMinor: snap.refundedByTxnId[txn.id] ?? 0
                                    )
                                }
                                .swipeActions(edge: .leading) {
                                    if txn.canEditInEntrySheet {
                                        Button {
                                            editingTxn = txn
                                        } label: {
                                            Text("编辑")
                                        }
                                        .tint(Theme.accent)
                                    }
                                }
                                .swipeActions(edge: .trailing) {
                                    if txn.canDeleteFromTransactionList {
                                        Button(role: .destructive) {
                                            delete(txn)
                                        } label: {
                                            Label("删除", systemImage: "trash")
                                        }
                                    }
                                }
                                .simultaneousGesture(
                                    LongPressGesture(minimumDuration: 0.35).onEnded { _ in
                                        enterBatchSelection(selecting: txn.id)
                                    }
                                )
                            }
                        }
                    } header: {
                        // 2.0 右下角悬浮按钮已移除，日汇总紧跟日期排列，不再被任何悬浮层遮挡。
                        HStack(spacing: 6) {
                            Text(AppCalendar.dayTitle(group.day))
                            Text("\(group.items.count) 笔")
                                .monospacedDigit()
                                .foregroundStyle(Theme.textTertiary)
                            if group.expenseMinor > 0 {
                                Text("·")
                                    .foregroundStyle(Theme.textTertiary)
                                Text("支出 \(Money.format(group.expenseMinor))")
                                    .monospacedDigit()
                            }
                            Spacer(minLength: 0)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.pageBackground)
        .listSectionSpacing(Theme.Layout.sectionSpacing)
        .contentMargins(.top, 0, for: .scrollContent)
        // 2.0 右下角悬浮按钮已取消，底部只需常规留白（由 listBottomClearance 给出）。
        .contentMargins(.bottom, listBottomClearance, for: .scrollContent)
    }

    /// 2.0 取消右下悬浮「记一笔」按钮（与全局去 FAB 一致，不再遮挡流水金额）：列表底部只留常规呼吸留白。
    private var listBottomClearance: CGFloat {
        Theme.Spacing.xxl
    }

    /// 明细页记一笔入口移至顶栏右侧 44pt 圆钮（保留从明细页一键记账，但不再浮在金额上方）。
    private var entryToolbarButton: some View {
        Button {
            Haptics.tap()
            showEntry = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .background(Theme.controlBackground, in: Circle())
                .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("记一笔")
        .accessibilityIdentifier("transactions.entry")
    }

    // MARK: - 自定义顶部栏

    private func topBar() -> some View {
        VStack(spacing: 0) {
            // 第一行：返回 + 页面标题 + 账户筛选 / 截图 / 搜索；第二行单独放周期切换。
            // 之前返回按钮、周期胶囊、右侧三键和居中标题全挤在同一行，390pt 宽屏约需 430pt，
            // 会互相挤压、盖住标题。拆成两行后所有按钮仍保持 44pt 热区，任何周期标题都不会撞车。
            HStack(spacing: 0) {
                // 从「今天」首页 push 进来时没有系统导航栏（.toolbar(.hidden)），返回按钮自己画。
                if showsBackButton {
                    Button {
                        Haptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .background(Theme.controlBackground, in: Circle())
                            .overlay(Circle().strokeBorder(Theme.divider.opacity(0.9), lineWidth: 0.5))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("返回")
                    .accessibilityIdentifier("transactions.back")
                    .padding(.trailing, Theme.Spacing.xs)
                }
                Text("明细")
                    .font(Theme.Fonts.cardTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Theme.Spacing.s)
                entryToolbarButton
                    .padding(.trailing, Theme.Spacing.s)
                trailingToolbar
            }
            .padding(.horizontal, Theme.Spacing.m)
            .frame(height: Theme.Layout.topBarHeight)

            HStack(spacing: 0) {
                periodMenu
                Spacer(minLength: 0)
                if isBatchSelecting {
                    HStack(spacing: Theme.Spacing.s) {
                        Text("已选 \(batchSelectedIds.count) 笔")
                            .font(Theme.Fonts.smallStrong)
                            .foregroundStyle(Theme.textSecondary)
                        Button("取消") { exitBatchSelection() }
                            .font(Theme.Fonts.footnoteStrong)
                            .foregroundStyle(Theme.accent)
                            .frame(minHeight: 44)
                    }
                } else {
                    Button {
                        enterBatchSelection(selecting: nil)
                    } label: {
                        Text("多选")
                            .font(Theme.Fonts.footnoteStrong)
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(Theme.cardBackground, in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("transactions.batchSelect")
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.s)
        }
        .background(Theme.pageBackground)
    }

    /// 筛选生效时在首页卡片下面留一条「只看某张卡 · 清除」，随时能退出去。
    @ViewBuilder
    private var filterBanner: some View {
        if let account = filterAccount {
            HStack(spacing: Theme.Spacing.s) {
                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.accent)
                Text("只看 \(account.displayName)")
                    .font(.footnote.weight(.medium))
                Spacer(minLength: 8)
                Button {
                    withAnimation(Theme.Motion.resolved(Theme.Motion.quick, reduceMotion: reduceMotion)) { accountFilter = nil }
                } label: {
                    Text("清除")
                        .font(Theme.Fonts.footnoteStrong)
                        .foregroundStyle(Theme.accent)
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除账户筛选")
            }
            .padding(.horizontal, Theme.Spacing.m)
            .background(Theme.accentSoft)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var trailingToolbar: some View {
        HStack(spacing: Theme.Spacing.s) {
            accountFilterMenu

            PhotosPicker(selection: $screenshotItem, matching: .images, photoLibrary: .shared()) {
                if isScreenshotBusy {
                    ProgressView()
                } else {
                    Image(systemName: "text.viewfinder")
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .frame(width: 44, height: Theme.Layout.toolbarControlHeight)
            .contentShape(Rectangle())
            .disabled(isScreenshotBusy)
            .accessibilityLabel("截图识别记账")

            Button {
                showSearch = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 44, height: Theme.Layout.toolbarControlHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("搜索")
        }
        .foregroundStyle(Theme.accent)
        .toolbarCapsuleStyle()
    }

    /// 账户筛选：选了某张卡之后，本页的合计、分组、环比都只看这张卡。
    private var accountFilterMenu: some View {
        Menu {
            Button {
                accountFilter = nil
            } label: {
                Label("全部账户", systemImage: accountFilter == nil ? "checkmark" : "tray.full")
            }
            let selectable = AccountOrdering.forPicker(accounts.filter { $0.deletedAt == nil && !$0.isSystem && bookMatches($0.bookId) })
            if !selectable.isEmpty {
                Divider()
                ForEach(selectable, id: \.id) { account in
                    Button {
                        accountFilter = account.id
                    } label: {
                        Label(account.displayName, systemImage: accountFilter == account.id ? "checkmark" : "creditcard")
                    }
                }
            }
        } label: {
            Image(systemName: filterAccount == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 44, height: Theme.Layout.toolbarControlHeight)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(filterAccount.map { "只看" + $0.displayName } ?? "筛选账户")
    }

    // MARK: - 周期切换

    private var periodMenu: some View {
        HStack(spacing: 0) {
            periodChevron(
                systemName: "chevron.left",
                label: "上一期",
                isEnabled: period.kind != .custom
            ) {
                period = period.shifted(by: -1)
            }

            periodPicker

            periodChevron(
                systemName: "chevron.right",
                label: "下一期",
                isEnabled: period.kind != .custom
            ) {
                period = period.shifted(by: 1)
            }
        }
        .toolbarCapsuleStyle()
    }

    /// 三个箭头统一字重与色阶，只按语义保留尺寸差异；禁用态也使用同一褪色比例。
    private func periodChevron(
        systemName: String,
        label: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isEnabled ? Theme.textSecondary : Theme.textTertiary.opacity(0.4))
                .frame(width: Theme.Layout.chevronButtonSize, height: Theme.Layout.toolbarControlHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }

    private var periodPicker: some View {
        Menu {
            Button {
                period = period.shifted(by: -1)
            } label: {
                Label("上一期", systemImage: "chevron.left")
            }
            .disabled(period.kind == .custom)

            Button {
                period = period.shifted(by: 1)
            } label: {
                Label("下一期", systemImage: "chevron.right")
            }
            .disabled(period.kind == .custom)

            Divider()

            ForEach(PeriodKind.allCases) { kind in
                Button {
                if kind == .custom {
                    // 五页常驻，onAppear 不会在切页时重跑；这里用当前周期初始化才不会跳回启动时的月份。
                    customStart = period.customStart ?? AppCalendar.startOfMonth(period.anchor)
                    customEnd = period.customEnd ?? Date()
                    showCustomRange = true
                } else {
                        period = PeriodRange(kind: kind, anchor: period.anchor)
                    }
                } label: {
                    if period.kind == kind {
                        Label(kind.displayName, systemImage: "checkmark")
                    } else {
                        Text(kind.displayName)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(period.compactTitle)
                    .font(Theme.Fonts.cardTitle)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .foregroundStyle(Theme.accent)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 12, alignment: .center)
            }
            .frame(height: Theme.Layout.toolbarControlHeight)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("当前周期 \(period.title())")
    }

    private var customRangeSheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("自定义区间", mode: .sheet, onLeading: { showCustomRange = false }) {
                    Button("确定") {
                        period = PeriodRange(
                            kind: .custom,
                            anchor: customStart,
                            customStart: customStart,
                            customEnd: customEnd
                        )
                        showCustomRange = false
                    }
                    .buttonStyle(.plain)
                    .ledgerHeaderCapsule(enabled: true)
                }
                Form {
                    DatePicker("开始", selection: $customStart, displayedComponents: .date)
                    DatePicker("结束", selection: $customEnd, in: customStart..., displayedComponents: .date)
                }
                .scrollContentBackground(.hidden)
                .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: - 汇总

    private func homeHeader(_ snap: Snapshot) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            monthSummaryCard(snap)
                .padding(.horizontal, Theme.Spacing.l)
        }
        .padding(.top, Theme.Spacing.s)
        .padding(.bottom, Theme.Spacing.s)
        // 与列表使用完全相同的纯色背景，不叠加渐变，避免出现横向色带。
        .background(Theme.pageBackground)
    }

    private func monthSummaryCard(_ snap: Snapshot) -> some View {
        let netWorth = snap.netWorthMinor
        // 2.0 去惊吓：上期基数小造成的大幅比例改说差额，不显示「较上期 +10444%」。
        let changeText: String? = {
            guard snap.previousExpenseMinor > 0 else { return nil }
            let t = InsightCopy.comparisonChangeText(current: snap.totals.expenseMinor, previous: snap.previousExpenseMinor)
            if t.hasPrefix("多") || t.hasPrefix("少") { return "较上期\(t)" }
            if t == "持平" { return "较上期持平" }
            return "较上期 \(t)"
        }()
        return HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HeroCardHeader(
                    eyebrow: (filterAccount.map { "\($0.displayName) · " } ?? "") + periodCardTitle,
                    trailing: changeText ?? ""
                )

                HeroAmountText(text: Money.format(snap.totals.expenseMinor))

                // 卡片是「本期」，这条是「最近 7 天」，口径不同，所以要标出来，否则数字对不上会被当成 bug。
                if snap.recentDaily.contains(where: { $0 > 0 }) {
                    HStack(spacing: Theme.Spacing.s) {
                        Text("近 7 天")
                            .font(Theme.Fonts.small)
                            .foregroundStyle(Theme.textSecondary)
                        WeeklySpendStrip(values: snap.recentDaily)
                            .frame(width: 108)
                        Spacer(minLength: 0)
                    }
                    .padding(.bottom, Theme.Spacing.xs)
                }

                HStack(alignment: .top, spacing: Theme.Spacing.xl) {
                    HeroMetric(title: "收入", value: Money.format(snap.totals.incomeMinor))
                    HeroMetric(title: "结余", value: Money.format(snap.totals.incomeMinor - snap.totals.expenseMinor))
                    Spacer(minLength: 0)
                    Text("昨日支出 \(Money.format(snap.yesterdayExpenseMinor))")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }

                Button {
                    TabRouter.shared.request(.assets)
                } label: {
                    HStack {
                        Text("净资产")
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text(Money.format(netWorth))
                            .font(Theme.Fonts.footnoteStrong)
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                        Image(systemName: "arrow.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    .padding(.top, Theme.Spacing.m)
                    .frame(minHeight: 44)
                    .overlay(alignment: .top) {
                        Rectangle().fill(Theme.divider).frame(height: 0.5)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("切换到资产页查看账户与净资产")
            }
        }
    }

    private func reminderRow(_ item: DueReminder) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "bell.badge")
                .font(.system(size: 14))
                .foregroundStyle(item.days <= 1 ? Theme.danger : Theme.warning)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(Theme.Fonts.rowTitle)
                Text(item.detail).font(Theme.Fonts.small).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Text(item.days == 0 ? "今天" : "\(item.days) 天后")
                .font(Theme.Fonts.smallStrong)
                .foregroundStyle(item.days <= 1 ? Theme.danger : Theme.warning)
        }
    }

    @ViewBuilder
    private func reminderDestination(_ item: DueReminder) -> some View {
        if let accountId = item.accountId, let account = accounts.first(where: { $0.id == accountId }) {
            AccountDetailView(account: account)
        } else if let loanId = item.loanId, let loan = loans.first(where: { $0.id == loanId }) {
            LoanDetailView(loan: loan)
        } else {
            EmptyView()
        }
    }

    private var emptyState: some View {
        PremiumEmptyState(
            systemImage: "square.and.pencil",
            title: "\(greeting)，从第一笔开始",
            message: "每一笔都清楚，月底自然心里有数。\n点击右上角「＋」记一笔。"
        )
    }

    /// 按当前时段打招呼（借鉴 Cookie 的时间感知设计）
    /// 主卡左上角的小标题：随周期粒度变化，比固定写「本期支出」更像一句人话。
    private var periodCardTitle: String {
        let calendar = AppCalendar.gregorian
        switch period.kind {
        case .day:
            return "当日支出"
        case .week:
            return "本周支出"
        case .month:
            return "\(calendar.component(.month, from: period.anchor))月支出"
        case .year:
            return "\(calendar.component(.year, from: period.anchor))年支出"
        case .custom:
            return "区间支出"
        }
    }

    private var greeting: String {
        let hour = AppCalendar.gregorian.component(.hour, from: Date())
        switch hour {
        case 5..<11: return "早上好"
        case 11..<13: return "中午好"
        case 13..<18: return "下午好"
        case 18..<23: return "晚上好"
        default: return "夜深了"
        }
    }

    private func showToast(_ message: String, actionTitle: String? = nil, duration: Double = 1.8, action: (() -> Void)? = nil) {
        // 新 toast 替换旧 toast 时取消旧计时器，否则第二条会比 5 秒更早消失。
        toastTask?.cancel()
        toastAction = action
        withAnimation(Theme.Motion.resolved(.spring(response: 0.3, dampingFraction: 0.8), reduceMotion: reduceMotion)) {
            toast = ToastState(message: message, actionTitle: actionTitle)
        }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            dismissToast()
        }
    }

    private func dismissToast() {
        toastTask?.cancel()
        toastTask = nil
        withAnimation(Theme.Motion.resolved(.easeOut(duration: 0.22), reduceMotion: reduceMotion)) {
            toast = nil
        }
        toastAction = nil
    }

    private func category(for txn: Txn, _ snap: Snapshot) -> Category? {
        guard let categoryId = txn.categoryId else { return nil }
        return snap.categoriesById[categoryId]
    }

    private func accountName(for txn: Txn, _ snap: Snapshot) -> String {
        snap.accountsById[txn.accountId]?.displayName ?? "—"
    }

    private func delete(_ txn: Txn) {
        var removed: [Txn] = [txn]
        txn.deletedAt = Date()
        txn.updatedAt = Date()
        // 删支出时连带软删除它的退款流水，撤销时一起恢复。
        if txn.type == .expense {
            for refund in RefundService.refunds(of: txn, all: activeTxns) {
                refund.deletedAt = Date()
                refund.updatedAt = Date()
                removed.append(refund)
            }
        }
        if txn.type == .transfer, let creditAccountId = txn.counterAccountId {
            StatementSettlementService.rebuild(
                accountId: creditAccountId,
                transactions: allTxns,
                statements: statements
            )
        }
        PersistenceGuard.save(context, "账单操作")
        refreshBalances()

        deletedBuffer.append(contentsOf: removed)
        Haptics.warning()
        showToast("已删除 \(removed.count) 条", actionTitle: "撤销", duration: 5) {
            restoreDeleted()
        }
    }

    /// 明细页删完回到列表时，用同一条 toast 接管撤销（K23）。
    /// 列表的 `allTxns` 查询只取 `deletedAt == nil`，被软删的流水必须绕过该谓词回捞。
    private func presentUndoEntry(_ entry: UndoCenter.Entry) {
        let ids = Set(entry.txnIds)
        guard let fetched = try? context.fetch(FetchDescriptor<Txn>()) else { return }
        let targets = fetched.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }
        deletedBuffer = targets
        showToast(entry.message, actionTitle: "撤销", duration: 5) {
            restoreDeleted()
        }
    }

    private func restoreDeleted() {
        let restored = deletedBuffer
        guard !restored.isEmpty else { return }
        let creditAccountIds = Set(restored.compactMap { $0.type == .transfer ? $0.counterAccountId : nil })
        // 撤销时让整行带着一点点回弹长回来：删除是缩掉，恢复不该是「啪」地出现。
        // 只把状态变更包进动画，结算与存盘留在外面，避免动画帧里夹带 IO。
        withAnimation(Theme.Motion.resolved(.spring(response: 0.36, dampingFraction: 0.72), reduceMotion: reduceMotion)) {
            for txn in restored {
                txn.deletedAt = nil
                txn.updatedAt = Date()
            }
            deletedBuffer = []
        }
        let restoredIds = Set(restored.map { $0.id })
        let transactions = allTxns.filter { !restoredIds.contains($0.id) } + restored
        for accountId in creditAccountIds {
            StatementSettlementService.rebuild(accountId: accountId, transactions: transactions, statements: statements)
        }
        PersistenceGuard.save(context, "账单操作")
        refreshBalances()
        Haptics.success()
    }

    private func refreshBalances() {
        let all: [Txn]
        do {
            all = try context.fetch(FetchDescriptor<Txn>())
        } catch {
            // 读不出流水时不能按空库重算，否则余额会被清零后落盘（D19/H11）。
            // 跳过这次重算，下一次打开 App 的启动校准会修正。
            return
        }
        BalanceService.refreshAll(accounts: accounts, transactions: all)
        PersistenceGuard.save(context, "账单操作")
    }

    // MARK: - 批量多选编辑（导入后改分类 / 改账户 / 改备注）

    private func enterBatchSelection(selecting id: UUID?) {
        Haptics.tap()
        isBatchSelecting = true
        if let id {
            batchSelectedIds.insert(id)
        }
    }

    private func exitBatchSelection() {
        isBatchSelecting = false
        batchSelectedIds = []
    }

    private func toggleBatchSelection(_ id: UUID) {
        if batchSelectedIds.contains(id) {
            batchSelectedIds.remove(id)
        } else {
            batchSelectedIds.insert(id)
        }
    }

    private func fetchSelectedLiveTxns() -> [Txn] {
        let fetched = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        return fetched.filter { batchSelectedIds.contains($0.id) && $0.deletedAt == nil }
    }

    private func registerBatchEditUndo(
        snapshots: [(UUID, TxnEditSnapshot)],
        message: String,
        refreshBalance: Bool
    ) {
        guard !snapshots.isEmpty else { return }
        UndoCenter.shared.offer(message: message, undoTitle: "撤销", duration: 5) {
            let allTxns = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
            let byId = Dictionary(allTxns.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for (id, snapshot) in snapshots {
                if let txn = byId[id] {
                    snapshot.apply(to: txn)
                }
            }
            if refreshBalance {
                let accountsAll = (try? context.fetch(FetchDescriptor<Account>())) ?? []
                BalanceService.refreshAll(accounts: accountsAll, transactions: allTxns)
                rebuildCreditStatementsAfterBatch(transactions: allTxns)
            }
            PersistenceGuard.save(context, "撤销批量编辑")
        }
    }

    private var batchEditToolbar: some View {
        VStack(spacing: Theme.Spacing.s) {
            HStack(spacing: Theme.Spacing.m) {
                Text("已选 \(batchSelectedIds.count) 笔")
                    .font(Theme.Fonts.rowTitleStrong)
                    .foregroundStyle(.primary)
                Spacer(minLength: Theme.Spacing.s)
                Button("全选本页") {
                    batchSelectedIds = Set(activeTxns.map(\.id))
                }
                .font(Theme.Fonts.smallStrong)
                .foregroundStyle(Theme.accent)
                .frame(minHeight: 44)
                Button("完成") { exitBatchSelection() }
                    .font(Theme.Fonts.footnoteStrong)
                    .foregroundStyle(Theme.accent)
                    .frame(minHeight: 44)
            }
            HStack(spacing: Theme.Spacing.s) {
                batchBarButton(title: "改分类", icon: "tag") {
                    let selected = fetchSelectedLiveTxns().filter { $0.deletedAt == nil && $0.canEditInEntrySheet && $0.type != .transfer }
                    let hasNonIncome = selected.contains { $0.type != .income }
                    batchCategoryKind = (!selected.isEmpty && !hasNonIncome) ? .income : .expense
                    let firstCatId = selected.first?.categoryId
                    let allShareSameCat = !selected.isEmpty && firstCatId != nil && selected.allSatisfy { $0.categoryId == firstCatId }
                    let sharedValidCat = allShareSameCat ? categories.first(where: {
                        $0.id == firstCatId && $0.kind == batchCategoryKind && $0.deletedAt == nil && !$0.isArchived
                    }) : nil
                    batchPickedCategoryId = sharedValidCat?.id ?? categories.first {
                        $0.bookId == targetBatchBookId && $0.kind == batchCategoryKind && $0.deletedAt == nil && !$0.isArchived
                    }?.id
                    showBatchCategoryPicker = true
                }
                batchBarButton(title: "改账户", icon: "creditcard") {
                    batchPickedAccountId = accounts.first {
                        $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && bookMatches($0.bookId)
                    }?.id
                    showBatchAccountPicker = true
                }
                batchBarButton(title: "改备注", icon: "square.and.pencil") {
                    batchNoteText = ""
                    showBatchNoteEditor = true
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.top, Theme.Spacing.s)
        .padding(.bottom, showsBackButton ? Theme.Spacing.s : Theme.Layout.tabBarHeight)
        .background(Theme.pageBackground)
        .overlay(alignment: .top) {
            LedgerHairline()
        }
    }

    private var targetBatchBookId: UUID? {
        BookScope.currentId ?? accounts.first(where: { bookMatches($0.bookId) })?.bookId
    }

    private func batchBarButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption)
                Text(title)
                    .font(Theme.Fonts.footnoteStrong)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(Theme.accent)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(batchSelectedIds.isEmpty)
        .opacity(batchSelectedIds.isEmpty ? 0.5 : 1)
    }

    private var batchCategorySheet: some View {
        let pool = categories
            .filter { $0.bookId == targetBatchBookId && $0.kind == batchCategoryKind && $0.deletedAt == nil && !$0.isArchived }
            .sorted { $0.sortOrder < $1.sortOrder }
        return VStack(spacing: 0) {
            paperBatchSheetHeader(title: "批量修改分类", onClose: { showBatchCategoryPicker = false })
            VStack(spacing: Theme.Spacing.m) {
                LedgerSegmentedControl(
                    options: [
                        LedgerSegmentedOption(value: CategoryKind.expense, title: "支出分类"),
                        LedgerSegmentedOption(value: CategoryKind.income, title: "收入分类")
                    ],
                    selection: $batchCategoryKind,
                    onSelect: { kind in
                        batchPickedCategoryId = categories.first {
                            $0.bookId == targetBatchBookId && $0.kind == kind && $0.deletedAt == nil && !$0.isArchived
                        }?.id
                    }
                )
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(pool, id: \.id) { category in
                            Button {
                                batchPickedCategoryId = category.id
                            } label: {
                                HStack(spacing: Theme.Spacing.m) {
                                    CategoryIconView(category: category, size: 34)
                                    Text(category.name)
                                        .font(Theme.Fonts.rowTitle)
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 0)
                                    if batchPickedCategoryId == category.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Theme.accent)
                                    }
                                }
                                .padding(.horizontal, Theme.Spacing.l)
                                .frame(minHeight: 50)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    .padding(.horizontal, Theme.Spacing.l)
                }
                VStack(spacing: Theme.Spacing.s) {
                    Toggle("同时为商户记住规则", isOn: $batchRememberRule)
                        .font(Theme.Fonts.footnote)
                        .tint(Theme.accent)
                    Button("保存修改") { applyBatchCategory() }
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Theme.accentSolid, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                        .disabled(batchPickedCategoryId == nil)
                }
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.m)
            }
        }
        .background(Theme.pageBackground)
        .presentationDetents([.large])
    }

    private var batchAccountSheet: some View {
        let pool = AccountOrdering.forPicker(accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && bookMatches($0.bookId)
        })
        return VStack(spacing: 0) {
            paperBatchSheetHeader(title: "批量修改账户", onClose: { showBatchAccountPicker = false })
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(pool, id: \.id) { account in
                        Button {
                            batchPickedAccountId = account.id
                        } label: {
                            HStack(spacing: Theme.Spacing.m) {
                                Image(systemName: account.type.iconSymbol)
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 24)
                                Text(account.displayName)
                                    .font(Theme.Fonts.rowTitle)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                                if batchPickedAccountId == account.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                            .padding(.horizontal, Theme.Spacing.l)
                            .frame(minHeight: 50)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .padding(Theme.Spacing.l)
            }
            Button("保存修改") { applyBatchAccount() }
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(Theme.accentSolid, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                .disabled(batchPickedAccountId == nil)
                .padding(.horizontal, Theme.Spacing.l)
                .padding(.bottom, Theme.Spacing.l)
        }
        .background(Theme.pageBackground)
        .presentationDetents([.medium, .large])
    }

    private var batchNoteSheet: some View {
        VStack(spacing: 0) {
            paperBatchSheetHeader(title: "批量修改备注", onClose: { showBatchNoteEditor = false })
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                Text("将统一设置已选 \(batchSelectedIds.count) 笔未删除流水的备注（清空即去掉备注）。")
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.textSecondary)
                TextField("输入新备注", text: $batchNoteText)
                    .font(Theme.Fonts.rowTitle)
                    .padding(Theme.Spacing.m)
                    .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    }
                HStack(spacing: Theme.Spacing.m) {
                    Button("清空备注") { batchNoteText = "" }
                        .font(Theme.Fonts.footnoteStrong)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(minHeight: 44)
                    Spacer()
                    Button("保存修改") { applyBatchNote() }
                        .font(Theme.Fonts.footnoteStrong)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .frame(height: 42)
                        .background(Theme.accentSolid, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                        .frame(minHeight: 44)
                }
                Spacer(minLength: 0)
            }
            .padding(Theme.Spacing.l)
        }
        .background(Theme.pageBackground)
        .presentationDetents([.height(260)])
    }

    private func paperBatchSheetHeader(title: String, onClose: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                HStack {
                    Button("取消", action: onClose)
                        .font(Theme.Fonts.footnoteStrong)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(minHeight: 44)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .frame(minHeight: 54)
            LedgerHairline()
        }
        .background(Theme.pageBackground)
    }

    /// 批量改分类准入：只改未删、可在记一笔编辑且非转账的流水，且流水收支方向必须与目标分类 `kind` 一致。
    static func canApplyBatchCategory(_ txn: Txn, to category: Category) -> Bool {
        guard txn.deletedAt == nil, txn.canEditInEntrySheet, txn.type != .transfer else { return false }
        switch txn.type {
        case .income: return category.kind == .income
        case .expense: return category.kind == .expense
        default: return false
        }
    }

    private func rebuildCreditStatementsAfterBatch(transactions allTxns: [Txn]) {
        let allAccounts = (try? context.fetch(FetchDescriptor<Account>())) ?? accounts
        let allStatements = (try? context.fetch(FetchDescriptor<Statement>())) ?? statements
        for account in allAccounts where account.type.isCreditLike && account.deletedAt == nil {
            StatementSettlementService.rebuild(
                accountId: account.id,
                transactions: allTxns,
                statements: allStatements
            )
        }
    }

    private func applyBatchCategory() {
        guard let categoryId = batchPickedCategoryId,
              let targetCategory = categories.first(where: { $0.id == categoryId }) else { return }
        let selected = fetchSelectedLiveTxns()
        // 只改方向与目标分类 kind 一致的普通收支流水：防收入挂支出分类并锁定、防转账与贷款关联流水被误改
        let editable = selected.filter { Self.canApplyBatchCategory($0, to: targetCategory) }
        let snapshots: [(UUID, TxnEditSnapshot)] = editable.map { ($0.id, TxnEditSnapshot(txn: $0)) }
        let now = Date()
        for txn in editable {
            txn.categoryId = targetCategory.id
            txn.isCategoryLocked = true
            txn.updatedAt = now
            if batchRememberRule, let payee = txn.payee, RuleHubStore.canonicalKeyword(payee) != nil {
                _ = try? RuleHubStore.rememberRule(
                    context: context,
                    keyword: payee,
                    categoryId: targetCategory.id,
                    kind: targetCategory.kind,
                    bookId: txn.bookId,
                    asUserConfirmed: true,
                    save: false,
                    computeImpact: false
                )
            }
        }
        finishBatchWrite(snapshots: snapshots, count: editable.count, refreshBalance: false, actionName: "批量修改分类")
        showBatchCategoryPicker = false
    }

    private func applyBatchAccount() {
        guard let accountId = batchPickedAccountId else { return }
        let selected = fetchSelectedLiveTxns()
        let editable = selected.filter {
            $0.deletedAt == nil && $0.canEditInEntrySheet && !($0.type == .transfer && $0.counterAccountId == accountId)
        }
        let snapshots: [(UUID, TxnEditSnapshot)] = editable.map { ($0.id, TxnEditSnapshot(txn: $0)) }
        let now = Date()
        for txn in editable {
            txn.accountId = accountId
            txn.updatedAt = now
        }
        finishBatchWrite(snapshots: snapshots, count: editable.count, refreshBalance: true, actionName: "批量修改账户")
        showBatchAccountPicker = false
    }

    private func applyBatchNote() {
        let selected = fetchSelectedLiveTxns().filter { $0.deletedAt == nil }
        let snapshots: [(UUID, TxnEditSnapshot)] = selected.map { ($0.id, TxnEditSnapshot(txn: $0)) }
        let trimmed = batchNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        for txn in selected {
            txn.note = trimmed.isEmpty ? nil : trimmed
            txn.updatedAt = now
        }
        finishBatchWrite(snapshots: snapshots, count: selected.count, refreshBalance: false, actionName: "批量修改备注")
        showBatchNoteEditor = false
    }

    private func finishBatchWrite(
        snapshots: [(UUID, TxnEditSnapshot)],
        count: Int,
        refreshBalance: Bool,
        actionName: String
    ) {
        guard count > 0 else {
            exitBatchSelection()
            return
        }
        if refreshBalance {
            guard let allTxns = try? context.fetch(FetchDescriptor<Txn>()),
                  let allAccounts = try? context.fetch(FetchDescriptor<Account>()) else {
                context.rollback()
                showToast("读取余额失败，已取消本次批量修改")
                return
            }
            BalanceService.refreshAll(accounts: allAccounts, transactions: allTxns)
            rebuildCreditStatementsAfterBatch(transactions: allTxns)
        }
        guard PersistenceGuard.save(context, "批量编辑流水") else {
            context.rollback()
            showToast("保存失败，已回滚，请重试")
            return
        }
        registerBatchEditUndo(snapshots: snapshots, message: "已\(actionName) \(count) 笔", refreshBalance: refreshBalance)
        cachedSnapshot = makeSnapshot()
        exitBatchSelection()
        showToast("已批量修改 \(count) 笔")
        Haptics.success()
    }
}

struct TxnRow: View {
    let txn: Txn
    let category: Category?
    let accountName: String
    var refundedMinor: Int64 = 0

    private var amountColor: Color {
        switch txn.type {
        case .income: return Theme.income
        case .transfer: return Theme.transfer
        case .adjustment: return Theme.transfer
        default: return .primary
        }
    }

    private var amountPrefix: String {
        switch txn.type {
        case .income: return "+"
        case .transfer: return ""
        case .adjustment: return txn.amountMinor >= 0 ? "+" : "-"
        default: return "-"
        }
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.m) {
            CategoryIconView(category: category, size: 44)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(primaryTitle)
                        .font(Theme.Fonts.rowTitleStrong)
                        .lineLimit(1)
                    if txn.isRefund {
                        Text("退款")
                            .font(Theme.Fonts.micro.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.income.opacity(0.14), in: Capsule())
                            .foregroundStyle(Theme.income)
                    }
                }
                HStack(spacing: 5) {
                    if let tag = subcategoryTag {
                        Text(tag)
                            .font(Theme.Fonts.micro)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.accentSoft, in: Capsule())
                            .foregroundStyle(Theme.accent)
                    }
                    Text(subtitle)
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .lineSpacing(1)
                        .lineLimit(1)
                }
            }

            Spacer()

            Text(amountPrefix + Money.format(Money.absMinor(txn.amountMinor)))
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(amountColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                // 右缘对齐：金额长短不一时数字尾巴齐，扫读更快。
                .frame(minWidth: 84, alignment: .trailing)
        }
        .padding(.vertical, 7)
    }

    private var primaryTitle: String {
        if let payee = txn.payee, !payee.isEmpty, !BillText.isPlaceholder(payee) { return payee }
        return category?.name ?? txn.type.displayName
    }

    /// 备注开头的二级标签单独渲染成小胶囊，正文不再重复它。
    private var subcategoryTag: String? {
        SeedData.subcategoryTag(in: txn.note)
    }

    /// 商家作为主标题，分类、备注与账户退居第二层，扫读更接近真实账单。
    private var subtitle: String {
        var parts: [String] = []
        if txn.payee?.isEmpty == false, let categoryName = category?.name {
            parts.append(categoryName)
        }
        if let note = SeedData.strippingSubcategoryTag(txn.note),
           !note.isEmpty,
           !BillText.isPlaceholder(note) {
            parts.append(note)
        }
        if refundedMinor > 0 {
            parts.append("已退 \(Money.format(refundedMinor))")
        }
        parts.append(accountName)
        return parts.joined(separator: " · ")
    }
}

/// 最近 7 天支出细条：只表达「哪天花了、多多少」，不标刻度也不交互。
private struct WeeklySpendStrip: View {
    let values: [Int64]

    var body: some View {
        let peak = max(values.max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                let ratio = Double(value) / Double(peak)
                Capsule()
                    .fill(Theme.accent.opacity(value > 0 ? 0.30 + 0.60 * ratio : 0.14))
                    .frame(height: max(3, 20 * ratio))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 20, alignment: .bottom)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("最近 7 天支出走势")
        .accessibilityValue(values.map { $0 > 0 ? Money.format($0) : "0 元" }.joined(separator: "，"))
    }
}
