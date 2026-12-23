import SwiftUI
import SwiftData

/// 数据健康度：一眼看出账本哪里不可信。
///
/// 判断逻辑在 `DataHealthReport`（纯函数、有单测），这里只管渲染与跳转，
/// 阈值改动只需要改一处、跑一次测试。
struct DataHealthView: View {
    @Query private var allTxns: [Txn]
    @Query private var accounts: [Account]
    @Query private var claims: [Claim]
    @Query private var statements: [Statement]
    @Query private var allCategories: [Ledger.Category]
    @AppStorage(BookScope.key) private var currentBookRaw = ""

    private var report: DataHealthReport {
        DataHealthReport.make(
            txns: allTxns,
            accounts: accounts,
            claims: claims,
            statements: statements,
            bookId: UUID(uuidString: currentBookRaw),
            categories: allCategories
        )
    }

    private var score: Int { report.score }

    private var scoreColor: Color {
        if score >= 85 { return Theme.income }
        if score >= 60 { return Theme.warning }
        return Theme.danger
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: Theme.Spacing.l) {
                    ZStack {
                        Circle()
                            .stroke(Color(.secondarySystemBackground), lineWidth: 8)
                        Circle()
                            .trim(from: 0, to: CGFloat(score) / 100)
                            .stroke(scoreColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        Text("\(score)")
                            .font(Theme.Fonts.amountL)
                            .monospacedDigit()
                    }
                    .frame(width: 72, height: 72)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("账本健康度")
                            .font(.subheadline.weight(.semibold))
                        Text(summaryText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, Theme.Spacing.s)
            }

            ForEach(report.issues) { issue in
                issueRow(issue)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.pageBackground)
        .ledgerTabBarClearance()
        .navigationTitle("数据健康")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var summaryText: String {
        "\(report.txnCount) 条流水 · \(report.accountCount) 个账户 · \(String(format: "%.0f%%", report.unclassifiedRatio * 100)) 未分类"
    }

    private func issueRow(_ issue: DataHealthIssue) -> some View {
        Group {
            if let route = issue.route {
                NavigationLink {
                    destination(route)
                        .hidesLedgerTabBarOnPush()
                } label: {
                    content(issue)
                }
            } else {
                content(issue)
            }
        }
    }

    private func content(_ issue: DataHealthIssue) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            Image(systemName: issue.symbol)
                .font(.system(size: 15))
                .foregroundStyle(color(issue.level))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(issue.title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Text(issue.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    private func color(_ level: InsightLevel) -> Color {
        switch level {
        case .warning: return Theme.warning
        case .positive: return Theme.income
        case .info: return Theme.accent
        }
    }

    @ViewBuilder
    private func destination(_ route: DataHealthRoute) -> some View {
        switch route {
        case .reconciliation:
            ReconciliationView()
        case .reimbursement:
            ClaimListView()
        case .accounts:
            AccountsView()
        case .categories:
            CategoryManageView()
        case .duplicates:
            DuplicateReviewView()
        }
    }
}
