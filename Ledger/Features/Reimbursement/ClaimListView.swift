import SwiftUI
import SwiftData

struct ClaimListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Claim.createdAt, order: .reverse) private var allClaims: [Claim]
    @Query(sort: \Txn.occurredAt, order: .reverse) private var allTxns: [Txn]
    @Query private var books: [Book]
    @AppStorage(BookScope.key) private var bookScopeRaw: String = ""

    @State private var showNew = false
    @State private var duplicateHint = false
    @State private var createFailed = false
    /// 与明细页同款：父视图重排时不再重算单据聚合。
    @State private var cachedSnapshot: Snapshot?

    private var liveClaims: [Claim] {
        allClaims.filter { $0.deletedAt == nil && BookScope.matches($0.bookId, raw: bookScopeRaw) }
    }
    private var liveTxns: [Txn] {
        allTxns.filter { $0.deletedAt == nil && BookScope.matches($0.bookId, raw: bookScopeRaw) }
    }

    /// 一次 body 只算一次的派生数据。
    /// 原来 `openClaims`/`closedClaims`/`monthPendingMinor` 每处引用都重算一遍统计；
    /// `claimRow` 更是每行都对全部流水做一次 filter——单据和流水一多就是「单据数 × 流水数」的二次开销。
    private struct Snapshot {
        struct ClaimAggregate {
            let count: Int
            let totalMinor: Int64
        }

        let openClaims: [Claim]
        let closedClaims: [Claim]
        /// 全部进行中单据的「已垫付 − 已发生退款」净额，与主卡大数字（毛额）同口径相减。
        let pendingNetMinor: Int64
        let draftMinor: Int64
        let submittedMinor: Int64
        let reimbursedMinor: Int64
        let claimAggregates: [UUID: ClaimAggregate]
    }

    private func makeSnapshot() -> Snapshot {
        let claims = liveClaims
        let txns = liveTxns

        var aggregates: [UUID: Snapshot.ClaimAggregate] = [:]
        for txn in txns where txn.type == .expense && txn.isReimbursable {
            guard let claimId = txn.claimId else { continue }
            let current = aggregates[claimId]
            aggregates[claimId] = Snapshot.ClaimAggregate(
                count: (current?.count ?? 0) + 1,
                totalMinor: (current?.totalMinor ?? 0) + txn.amountMinor
            )
        }

        func total(_ statuses: Set<ClaimStatus>) -> Int64 {
            claims
                .filter { statuses.contains($0.status) }
                .reduce(Int64(0)) { sum, claim in
                    sum + (aggregates[claim.id]?.totalMinor ?? 0)
                }
        }

        let openIds = Set(claims.filter { $0.status == .draft || $0.status == .submitted }.map(\.id))
        let txnsById = Dictionary(txns.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var pendingGross: Int64 = 0
        var pendingRefund: Int64 = 0
        for txn in txns {
            if txn.type == .expense, txn.isReimbursable,
               let claimId = txn.claimId, openIds.contains(claimId) {
                pendingGross += txn.amountMinor
            }
            if RefundService.isRefund(txn),
               let originalId = txn.refundOfTxnId,
               let original = txnsById[originalId],
               original.type == .expense, original.isReimbursable,
               let claimId = original.claimId, openIds.contains(claimId) {
                pendingRefund += txn.amountMinor
            }
        }

        return Snapshot(
            openClaims: claims.filter { $0.status == .draft || $0.status == .submitted },
            closedClaims: claims.filter { $0.status == .reimbursed || $0.status == .closed },
            pendingNetMinor: max(0, pendingGross - pendingRefund),
            draftMinor: total([.draft]),
            submittedMinor: total([.submitted]),
            reimbursedMinor: total([.reimbursed]),
            claimAggregates: aggregates
        )
    }

    private var snapshotKey: String {
        let claimStamp = liveClaims.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        let txnStamp = liveTxns.reduce(0.0) { $0 + $1.updatedAt.timeIntervalSince1970 }
        return "\(liveClaims.count)|\(claimStamp)|\(liveTxns.count)|\(txnStamp)|\(bookScopeRaw)"
    }

    var body: some View {
        let snap = cachedSnapshot ?? makeSnapshot()
        // 本页由「今天」首页或「数据健康」push 进来，不再自包 NavigationStack：
        // 栈里套栈在真机上会先闪回根页、再点直接闪退；返回按钮由外层导航栈的系统导航栏提供。
        return List {
                Section {
                    summaryCard(snap)
                        .listRowInsets(EdgeInsets(top: Theme.Spacing.m, leading: 0, bottom: Theme.Spacing.s, trailing: 0))
                        .listRowBackground(Color.clear)
                }

                Section("进行中") {
                    if snap.openClaims.isEmpty {
                        PremiumEmptyState(
                            systemImage: "doc.badge.plus",
                            title: "还没有进行中的报销单",
                            message: "记一笔时勾选「可报销」，垫付就会自动挂到当月草稿单。",
                            actionTitle: "新建本月报销单",
                            action: { createClaim() }
                        )
                    }
                    ForEach(snap.openClaims, id: \.id) { claim in
                        NavigationLink {
                            ClaimDetailView(claim: claim)
                                .hidesLedgerTabBarOnPush()
                        } label: {
                            claimRow(claim, snap)
                        }
                    }
                }

                Section("已完成") {
                    if snap.closedClaims.isEmpty {
                        LedgerEmptyRow(text: "还没有已完成的报销单 · 到账或关闭后会归档到这里", symbol: "checkmark.circle")
                    }
                    ForEach(snap.closedClaims, id: \.id) { claim in
                        NavigationLink {
                            ClaimDetailView(claim: claim)
                                .hidesLedgerTabBarOnPush()
                        } label: {
                            claimRow(claim, snap)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .listSectionSpacing(Theme.Layout.sectionSpacing)
            .ledgerTabBarClearance()
            .navigationTitle("报销")
            .navigationBarTitleDisplayMode(.inline)
            .alert("本月已有报销单", isPresented: $duplicateHint) {
                Button("好", role: .cancel) {}
            } message: {
                Text("草稿单已存在，垫付条目都记在同一单里，无需重复新建。")
            }
            .alert("无法新建报销单", isPresented: $createFailed) {
                Button("好", role: .cancel) {}
            } message: {
                Text("当前没有可用账本，请先到 设置 → 账本管理 新建账本。")
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        ClaimReportView()
                            .hidesLedgerTabBarOnPush()
                    } label: {
                        Image(systemName: "doc.text.magnifyingglass")
                            .toolbarCapsuleLabel()
                            .accessibilityLabel("报销报表")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { createClaim() } label: {
                        Image(systemName: "plus")
                            .toolbarCapsuleLabel()
                            .accessibilityLabel("新建报销单")
                    }
                }
            }
        .task(id: snapshotKey) {
            // 同上：条数不变但金额/状态变了时也要刷新，否则报销页数字不跟手。
            cachedSnapshot = makeSnapshot()
        }
    }

    private func summaryCard(_ snap: Snapshot) -> some View {
        HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                HeroCardHeader(eyebrow: "待报销合计", trailing: "\(snap.openClaims.count) 单进行中")

                // 大数字取全部进行中单据的「待提交 + 已提交」，下面三列同源。
                HeroAmountText(text: Money.format(snap.draftMinor + snap.submittedMinor))

                HStack(alignment: .top, spacing: Theme.Spacing.l) {
                    HeroMetric(title: "待提交", value: Money.format(snap.draftMinor))
                    HeroMetric(title: "已提交", value: Money.format(snap.submittedMinor))
                    HeroMetric(title: "已到账", value: Money.format(snap.reimbursedMinor))
                }

                let grossPending = snap.draftMinor + snap.submittedMinor
                if snap.pendingNetMinor < grossPending {
                    Text("其中已扣退款 \(Money.format(grossPending - snap.pendingNetMinor))")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                }

                Rectangle()
                    .fill(Theme.divider)
                    .frame(height: 0.5)
                    .padding(.top, Theme.Spacing.xs)

                HStack(spacing: Theme.Spacing.s) {
                    Label("垫付清晰，到账可查", systemImage: "checkmark.seal")
                    Spacer(minLength: Theme.Spacing.s)
                    Text("已完成 \(snap.closedClaims.count) 单")
                }
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    private func claimRow(_ claim: Claim, _ snap: Snapshot) -> some View {
        let aggregate = snap.claimAggregates[claim.id]
        return HStack(spacing: Theme.Spacing.m) {
            LedgerIconBadge(systemImage: claimIcon(claim.status), tint: badgeColor(claim.status), size: 42)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(claim.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    LedgerBadge(text: claim.status.displayName, tint: badgeColor(claim.status))
                }
                HStack {
                    Text("\(aggregate?.count ?? 0) 笔 · \(claim.periodMonth)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(Money.format(aggregate?.totalMinor ?? 0))
                        .font(Theme.Fonts.amountM)
                        .monospacedDigit()
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func claimIcon(_ status: ClaimStatus) -> String {
        switch status {
        case .draft: "doc.badge.plus"
        case .submitted: "paperplane"
        case .reimbursed: "checkmark.seal"
        case .closed: "archivebox"
        }
    }

    private func badgeColor(_ status: ClaimStatus) -> Color {
        switch status {
        case .draft: return Theme.accent
        case .submitted: return Theme.warning
        case .reimbursed: return Theme.income
        case .closed: return .secondary
        }
    }

    private func createClaim() {
        guard let bookId = BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id else {
            createFailed = true
            return
        }
        let monthKey = AppCalendar.monthKey(Date())
        // 记账页「可报销」已经自动建过当月草稿；这里再建一张会把垫付拆散到两张单。
        if liveClaims.contains(where: { $0.status == .draft && $0.periodMonth == monthKey }) {
            duplicateHint = true
            return
        }
        let claim = Claim(bookId: bookId, title: "\(monthKey) 报销", periodMonth: monthKey)
        context.insert(claim)
        PersistenceGuard.save(context, "报销单")
        Haptics.success()
    }
}
