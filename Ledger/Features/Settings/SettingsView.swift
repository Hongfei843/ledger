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

    var body: some View {
        NavigationStack {
            List {
                Section {
                    brandRow
                        .listRowBackground(Color.clear)
                }

                Section("记账与预算") {
                    settingsLink("账本管理", systemImage: "books.vertical") { BookManageView() }
                    settingsLink("分类管理", systemImage: "square.grid.2x2") { CategoryManageView() }
                    settingsLink("常用组合", systemImage: "bolt") { QuickTemplateListView() }
                    settingsLink("周期记账", systemImage: "repeat") { RecurringListView() }
                    settingsLink("预算", systemImage: "gauge.with.dots.needle.50percent") { BudgetView() }
                }

                Section("导入与核对") {
                    settingsLink("截图记账", systemImage: "text.viewfinder") { ScreenshotGuideView() }
                    settingsLink("导入账单", systemImage: "square.and.arrow.down") { ImportView() }
                    settingsLink("账单比对", systemImage: "checklist") { BillCompareView() }
                }

                Section("资产与计划") {
                    settingsLink("资金计划", systemImage: "calendar") { CashFlowPlanView() }
                    settingsLink("对账", systemImage: "checkmark.circle") { ReconciliationView() }
                    settingsLink("借入借出", systemImage: "arrow.left.arrow.right") { DebtListView() }
                }

                Section("数据") {
                    metricsRow
                        .listRowSeparator(.hidden)
                    settingsLink("数据健康", systemImage: "heart.text.square") { DataHealthView() }
                    settingsLink("导出分析包", systemImage: "square.and.arrow.up") { ExportView() }
                    settingsLink("备份与恢复", systemImage: "externaldrive") { BackupRestoreView() }
                    settingsLink("回收站", systemImage: "trash") { TrashView() }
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
                        HStack(spacing: 2) {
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
                        .font(.system(size: 12))
                }

                Section {
                    LabeledContent("版本", value: appVersionText)
                    LabeledContent("数据存储", value: "仅本机，不上传")
                } header: {
                    Text("关于")
                } footer: {
                    Text("全部数据保存在本机，不联网、无广告、无跟踪。")
                        .font(.system(size: 12))
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .contentMargins(.top, 0, for: .scrollContent)
            .listSectionSpacing(Theme.Layout.sectionSpacing)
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
                .frame(width: 46, height: 46)
                .background(Theme.heroGradient, in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
                .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text("轻账")
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                Text("把每一笔记成确定性")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Label("本机私密", systemImage: "lock.shield")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.accent.opacity(0.11), in: Capsule())
        }
        .padding(.vertical, 4)
    }

    // MARK: - 统一列表行

    private func settingsLink<Destination: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 32, height: 32)
                    .background(Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .frame(minHeight: 44)
        }
    }

    // MARK: - 数据概览

    private var metricsRow: some View {
        HStack(spacing: Theme.Spacing.l) {
            settingsMetric(title: "有效流水", value: "\(liveTxns.count)", unit: "笔")
            Divider().frame(height: 30)
            settingsMetric(title: "当前账户", value: "\(liveAccounts.count)", unit: "个")
        }
        .padding(.vertical, Theme.Spacing.xs)
    }

    private func settingsMetric(title: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(unit)
                    .font(.system(size: 12, weight: .medium))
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
                .frame(width: 26, height: 26)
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
                .frame(width: 34, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}