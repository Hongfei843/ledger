import SwiftUI
import SwiftData
import UIKit

struct SettingsView: View {
    /// 从「今天」右上角齿轮以 sheet 打开时显示「关闭」；作为常驻页面时为 false。
    var showsCloseButton: Bool = false

    init(showsCloseButton: Bool = false) {
        self.showsCloseButton = showsCloseButton
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var txns: [Txn]
    @Query private var accounts: [Account]
    @Query private var loans: [Loan]
    @Query private var scheduleItems: [LoanScheduleItem]
    @Query private var recurringRules: [RecurringRule]
    @AppStorage(CategoryIcon.styleKey) private var iconStyle: String = IconStyle.symbol.rawValue
    @AppStorage(Theme.accentHexKey) private var accentHex: String = Theme.defaultAccentHex
    @AppStorage(NotificationService.enabledKey) private var remindersEnabled = false
    @AppStorage("security.lockEnabled") private var lockEnabled = false
    @AppStorage(Haptics.enabledKey) private var hapticsEnabled = true
    @AppStorage(BookScope.key) private var currentBookRaw = ""
    /// 切页耗时读数（真机排查性能用，见「关于」）
    @ObservedObject private var perf = PerfMetrics.store

    private var liveTxns: [Txn] {
        txns.filter { $0.deletedAt == nil && BookScope.matches($0.bookId, raw: currentBookRaw) }
    }
    private var liveAccounts: [Account] {
        accounts.filter { $0.deletedAt == nil && BookScope.matches($0.bookId, raw: currentBookRaw) }
    }

    /// 从 Info.plist 读取真实版本，避免写死
    private var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }

    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.xs), count: 4)

    /// 真机排查用：最近一次切页耗时 + 最慢的那一页；还没有记录时显示「—」
    private var tabSwitchCostText: String {
        let samples = perf.samples.filter { $0.label.hasPrefix("tabSwitch") }
        guard let last = samples.last else { return "—" }
        guard let worst = samples.max(by: { $0.milliseconds < $1.milliseconds }) else {
            return String(format: "%.0f ms", last.milliseconds)
        }
        let tabName = worst.label.replacingOccurrences(of: "tabSwitch:", with: "")
        let builds = perf.samples.filter { $0.label.hasPrefix("tabBuild") }
        let build = builds.last.map { String(format: " · 构建 %.0f ms", $0.milliseconds) } ?? ""
        return String(format: "最近 %.0f ms · 最慢 %.0f ms（%@）%@", last.milliseconds, worst.milliseconds, tabName, build)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    brandRow
                        .listRowBackground(Color.clear)
                }

                Section("记账") {
                    entryGrid {
                        tile("账本管理", systemImage: "books.vertical", route: .books)
                        tile("分类管理", systemImage: "square.grid.2x2", route: .categories)
                        tile("常用组合", systemImage: "bolt", route: .templates)
                        tile("周期记账", systemImage: "repeat", route: .recurring)
                        tile("截图记账", systemImage: "text.viewfinder", route: .screenshotGuide)
                        tile("导入账单", systemImage: "square.and.arrow.down", route: .importBills)
                        tile("账单比对", systemImage: "checklist", route: .billCompare)
                        tile("预算", systemImage: "gauge.with.dots.needle.50percent", route: .budget)
                    }
                }

                Section("资产") {
                    entryGrid(filledColumns: 3) {
                        // 「账户管理」「资产总览」不再放这里：资产 Tab 已是一级入口，
                        // 同一件事出现两次只会让用户犹豫（docs\00 P1-7 合并重复入口）。
                        tile("资金计划", systemImage: "calendar", route: .cashPlan)
                        tile("对账", systemImage: "checkmark.circle", route: .reconciliation)
                        tile("借入借出", systemImage: "arrow.left.arrow.right", route: .debts)
                    }
                }

                Section("数据") {
                    // 概览数字与三个入口放在同一行里：分成两个 List 行时中间会多出
                    // 「上一行下边距 + 下一行上边距」，看起来像断层，图标也会比上面两组偏左。
                    VStack(spacing: Theme.Spacing.s) {
                        metricsRow
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.xs), count: 4), spacing: Theme.Spacing.xs) {
                            tile("数据健康", systemImage: "heart.text.square", route: .dataHealth)
                            tile("导出分析包", systemImage: "square.and.arrow.up", route: .export)
                            tile("备份与恢复", systemImage: "externaldrive", route: .backup)
                            tile("回收站", systemImage: "trash", route: .trash)
                        }
                    }
                    .listRowSeparator(.hidden)
                }

                Section("偏好") {
                    Picker("分类图标", selection: $iconStyle) {
                        ForEach(IconStyle.allCases) { style in
                            Text(style.displayName).tag(style.rawValue)
                        }
                    }

                    HStack {
                        Text("主题色")
                        Spacer(minLength: Theme.Spacing.s)
                        HStack(spacing: 9) {
                            ForEach(Theme.presets) { preset in
                                themeDot(preset)
                            }
                        }
                    }

                    Toggle("还款提醒", isOn: $remindersEnabled)
                        .onChange(of: remindersEnabled) { _, enabled in
                            Task {
                                if enabled {
                                    let granted = await NotificationService.requestAuthorization()
                                    if !granted {
                                        remindersEnabled = false
                                        return
                                    }
                                }
                                NotificationService.reschedule(
                                    loans: loans,
                                    items: scheduleItems,
                                    accounts: accounts,
                                    rules: recurringRules
                                )
                            }
                        }

                    Toggle("触感反馈", isOn: $hapticsEnabled)
                        .accessibilityHint("关闭后记账、保存、删除等操作不再震动")

                    Toggle("面容 ID / 密码锁", isOn: $lockEnabled)
                        .onChange(of: lockEnabled) { _, enabled in
                            Task {
                                if enabled {
                                    let ok = await BiometricLock.authenticate(reason: "开启应用锁")
                                    if !ok {
                                        await MainActor.run { lockEnabled = false }
                                    }
                                }
                                // 锁开关变化后按脱敏口径重排通知，避免旧的含金额通知残留。
                                NotificationService.reschedule(context: modelContext)
                            }
                        }
                }

                Section {
                    NavigationLink {
                        ResetDataView()
                    } label: {
                        Label("初始化数据", systemImage: "arrow.counterclockwise")
                            .foregroundStyle(Theme.danger)
                    }
                } header: {
                    Text("维护")
                } footer: {
                    Text("提醒包含：贷款与信用卡到期、账单日次日登记、每月 1 号对账、每周日备份；全部本地通知，不联网。开启「面容 ID / 密码锁」后，每次从后台回来都需要验证。")
                }

                Section {
                    LabeledContent("版本", value: appVersionText)
                    LabeledContent("数据存储", value: "仅本机，不上传")
                    // 真机排查卡顿用：最近一次切 Tab 从点到这一帧提交完成的耗时。
                    LabeledContent("切页耗时", value: tabSwitchCostText)
                } header: {
                    Text("关于")
                } footer: {
                    // 这两个数含义不同，不写清楚会被当成「同一个数字怎么对不上」。
                    Text("「构建」是把这一页数据算出来花的时间（CPU），总耗时还包含 0.12 秒切换动画。判断卡顿看「构建」：长期超过 50 毫秒才需要继续优化。")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .contentMargins(.top, 0, for: .scrollContent)
            .listSectionSpacing(Theme.Layout.sectionSpacing)
            .ledgerTabBarClearance()
            .navigationDestination(item: $route) { destinationView(for: $0) }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsCloseButton {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("关闭") { dismiss() }
                    }
                }
            }
        }
    }

    // MARK: - 品牌区

    /// 品牌区只做「身份 + 数据在哪」的交代，一行高度，不再占掉小半屏。
    private var brandRow: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "banknote.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Theme.heroGradient, in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
                .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
            VStack(alignment: .leading, spacing: 2) {
                Text("轻账")
                    .font(Theme.Fonts.title)
                Text("把每一笔记成确定性")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Label("本机私密", systemImage: "lock.shield")
                .font(Theme.Fonts.micro)
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Theme.accent.opacity(0.10), in: Capsule())
        }
        .padding(.vertical, 2)
    }

    // MARK: - 入口宫格

    /// 宫格里用按钮 + 单点导航，而不是 List 里的 NavigationLink：
    /// 后者会给每个格子加一个「>」指示符，一行四个格子就变成四个多余的箭头。
    private enum SettingsRoute: String, Hashable, Identifiable {
        case books, categories, templates, recurring, screenshotGuide, importBills, billCompare, budget
        case accounts, assetOverview, cashPlan, reconciliation, debts
        case dataHealth, export, backup, trash
        var id: String { rawValue }
    }

    @State private var route: SettingsRoute?

    /// 一组入口：列数按本组条目数决定。
    /// 「记账」8 个按 4 列排两行；「资产」「数据」各 3 个按 3 列平分，
    /// 否则 4 列网格最后一行只有 3 个，右边空出一格，看着像没对齐。
    private func entryGrid<Content: View>(filledColumns: Int = 4, @ViewBuilder content: () -> Content) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.xs), count: filledColumns), spacing: Theme.Spacing.xs) {
            content()
        }
        .padding(.vertical, 2)
        .listRowSeparator(.hidden)
    }

    private func tile(_ title: String, systemImage: String, route target: SettingsRoute) -> some View {
        Button {
            route = target
        } label: {
            // 图标与标题居中：整组看起来是一条对称的带子，
            // 而不是「左边一列图标、右边一片空白」。
            VStack(spacing: 6) {
                LedgerIconBadge(systemImage: systemImage, size: 38)
                Text(title)
                    .font(Theme.Fonts.micro)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }

    @ViewBuilder
    private func destinationView(for route: SettingsRoute) -> some View {
        switch route {
        case .books: BookManageView()
        case .categories: CategoryManageView()
        case .templates: QuickTemplateListView()
        case .recurring: RecurringListView()
        case .screenshotGuide: ScreenshotGuideView()
        case .importBills: ImportView()
        case .billCompare: BillCompareView()
        case .budget: BudgetView()
        case .accounts: AccountsView()
        case .assetOverview: AssetOverviewView()
        case .cashPlan: CashFlowPlanView()
        case .reconciliation: ReconciliationView()
        case .debts: DebtListView()
        case .dataHealth: DataHealthView()
        case .export: ExportView()
        case .backup: BackupRestoreView()
        case .trash: TrashView()
        }
    }

    // MARK: - 数据概览

    private var metricsRow: some View {
        HStack(spacing: Theme.Spacing.l) {
            settingsMetric(title: "有效流水", value: "\(liveTxns.count)", unit: "笔")
            Divider().frame(height: 26)
            settingsMetric(title: "当前账户", value: "\(liveAccounts.count)", unit: "个")
        }
        .padding(.vertical, Theme.Spacing.xs)
    }

    private func settingsMetric(title: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(Theme.Fonts.amountM)
                    .monospacedDigit()
                Text(unit)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func themeDot(_ preset: Theme.Preset) -> some View {
        let hex = String(format: "%06X", preset.hex)
        let selected = accentHex.uppercased() == hex
        return Button {
            accentHex = hex
            Haptics.selection()
        } label: {
            Circle()
                .fill(Color(hex: preset.hex))
                .frame(width: 24, height: 24)
                .overlay(
                    Circle().stroke(Color.primary.opacity(selected ? 0.55 : 0), lineWidth: 2)
                )
                .overlay(
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.28), radius: 1)
                        .opacity(selected ? 1 : 0)
                )
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(preset.name)
    }
}
