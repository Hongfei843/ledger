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
        let monthPendingMinor: Int64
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

        return Snapshot(
            openClaims: claims.filter { $0.status == .draft || $0.status == .submitted },
            closedClaims: claims.filter { $0.status == .reimbursed || $0.status == .closed },
            monthPendingMinor: StatsEngine.summary(
                range: AppCalendar.monthInterval(containing: Date()),
                caliber: .personal,
                txns: txns,
                claims: claims
            ).pendingMinor,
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
        return NavigationStack {
            List {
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
                            message: "记一笔时勾选「可报销」，垫付就会自动挂到当月草稿单。"
                        )
                    }
                    ForEach(snap.openClaims, id: \.id) { claim in
                        NavigationLink {
                            ClaimDetailView(claim: claim)
                        } label: {
                            claimRow(claim, snap)
                        }
                    }
                }

                Section("已完成") {
                    if snap.closedClaims.isEmpty {
                        LedgerEmptyRow(text: "还没有已完成的报销单", symbol: "checkmark.circle")
                    }
                    ForEach(snap.closedClaims, id: \.id) { claim in
                        NavigationLink {
                            ClaimDetailView(claim: claim)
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
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        ClaimReportView()
                    } label: {
                        Image(systemName: "doc.text.magnifyingglass").toolbarCapsuleLabel()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { createClaim() } label: {
                        Image(systemName: "plus").toolbarCapsuleLabel()
                    }
                }
            }
        }
        .task(id: snapshotKey) {
            // 同上：条数不变但金额/状态变了时也要刷新，否则报销页数字不跟手。
            cachedSnapshot = makeSnapshot()
        }
    }

    private func summaryCard(_ snap: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            HStack {
                Text("本月待报销")
                    .font(.caption.weight(.semibold))
                    .tracking(1.2)
                Spacer()
                LedgerBadge(text: "\(snap.openClaims.count) 单进行中", tint: .white)
            }
            .foregroundStyle(.white.opacity(0.80))

            // 大数字取「待提交 + 已提交」：这才是还没回来的钱，和下面三列同源。
            // monthPendingMinor 是扣过退款的净额，两者口径不同，直接拿它当主数字会和分列对不上。
            Text(Money.format(snap.draftMinor + snap.submittedMinor))
                .font(Theme.Fonts.amountXL)
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.58)

            HStack(spacing: Theme.Spacing.l) {
                heroColumn("待提交", snap.draftMinor)
                heroColumn("已提交", snap.submittedMinor)
                heroColumn("已到账", snap.reimbursedMinor)
            }

            if snap.monthPendingMinor < snap.draftMinor + snap.submittedMinor {
                Text("其中已扣退款 \(Money.format(snap.draftMinor + snap.submittedMinor - snap.monthPendingMinor))")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.66))
            }

            Rectangle()
                .fill(.white.opacity(0.16))
                .frame(height: 0.5)
                .padding(.top, Theme.Spacing.xs)

            HStack(spacing: Theme.Spacing.s) {
                Label("垫付清晰，到账可查", systemImage: "checkmark.seal")
                Spacer(minLength: Theme.Spacing.s)
                Text("已完成 \(snap.closedClaims.count) 单")
            }
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.66))
        }
        .padding(Theme.Spacing.xl)
        .background(Theme.heroGradient, in: RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Circle()
                .fill(.white.opacity(0.07))
                .frame(width: 150, height: 150)
                .offset(x: 54, y: -64)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
    }

    private func heroColumn(_ title: String, _ minor: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.70))
            Text(Money.format(minor))
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
            ?? books.first(where: { $0.deletedAt == nil })?.id else { return }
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
