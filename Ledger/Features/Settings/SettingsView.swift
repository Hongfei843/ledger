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

    private var iconStyleDisplayName: String {
        IconStyle(rawValue: iconStyle)?.displayName ?? IconStyle.symbol.displayName
    }

    private func gridColumns(_ count: Int) -> [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.xs), count: max(count, 1))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 顶栏固定在状态栏下方：常驻 Tab 页滚动后内容不再钻到状态栏下面。
                settingsHeader
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.xs)
                    .padding(.bottom, Theme.Spacing.xs)

                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                        brandRow

                        gridSection("记账与预算", columns: 5) {
                            settingsTile("账本管理", systemImage: "books.vertical") { BookManageView() }
                            settingsTile("分类管理", systemImage: "square.grid.2x2") { CategoryManageView() }
                            settingsTile("常用组合", systemImage: "bolt") { QuickTemplateListView() }
                            settingsTile("周期记账", systemImage: "repeat") { RecurringListView() }
                            settingsTile("预算", systemImage: "gauge.with.dots.needle.50percent") { BudgetView() }
                        }

                        gridSection("导入与核对", columns: 3) {
                            settingsTile("截图记账", systemImage: "text.viewfinder") { ScreenshotGuideView() }
                            settingsTile("导入账单", systemImage: "square.and.arrow.down") { ImportView() }
                            settingsTile("账单比对", systemImage: "checklist") { BillCompareView() }
                        }

                        gridSection("资产与计划", columns: 3) {
                            settingsTile("资金计划", systemImage: "calendar") { CashFlowPlanView() }
                            settingsTile("对账", systemImage: "checkmark.circle") { ReconciliationView() }
                            settingsTile("借入借出", systemImage: "arrow.left.arrow.right") { DebtListView() }
                        }

                        dataSection
                        preferencesSection
                        maintenanceSection
                        aboutSection
                    }
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.s)
                    // 常驻 Tab 页：给底部 Tab 栏和悬浮按钮留足空间，最后一张卡不被压住。
                    .padding(.bottom, 112)
                }
            }
            .background { Theme.pageBackground.ignoresSafeArea() }
            .navigationTitle("设置")
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    // MARK: - 顶栏与品牌

    private var settingsHeader: some View {
        HStack(alignment: .center) {
            Text("设置")
                .font(Theme.Fonts.pageTitle)
            Spacer()
            if showsCloseButton {
                LedgerIconButton(systemName: "xmark", label: "关闭设置") {
                    Haptics.tap()
                    dismiss()
                }
            }
        }
        .frame(minHeight: 52)
    }

    /// 品牌区只做「身份 + 数据在哪」的交代，一行高度，不占半屏。
    private var brandRow: some View {
        HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "banknote.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Theme.accentSolid, in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("轻账")
                    .font(.system(size: 20, weight: .bold))
                Text("把每一笔记成确定性")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: Theme.Spacing.s)
            Label("本机私密", systemImage: "lock.shield")
                .font(Theme.Fonts.micro)
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 9)
                .frame(minHeight: 28)
                .background(Theme.accentSoft, in: Capsule())
        }
        .padding(.horizontal, Theme.Spacing.xs)
    }

    // MARK: - 紧凑网格分区

    private func gridSection<Content: View>(
        _ title: String,
        columns: Int,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(title)
                .font(Theme.Fonts.sectionLabel)
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, Theme.Spacing.xs)
            LazyVGrid(columns: gridColumns(columns), spacing: Theme.Spacing.s) {
                content()
            }
            .padding(Theme.Spacing.s)
            .cardStyle()
        }
    }

    private func settingsTile<Destination: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
                .hidesLedgerTabBarOnPush()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 40, height: 40)
                    .background(Theme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Text(title)
                    .font(Theme.Fonts.small)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 68)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }

    // MARK: - 数据

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("数据")
                .font(Theme.Fonts.sectionLabel)
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, Theme.Spacing.xs)

            VStack(spacing: 0) {
                metricsRow
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.m)
                    .padding(.bottom, Theme.Spacing.s)
                Divider().padding(.leading, Theme.Spacing.l)
                LazyVGrid(columns: gridColumns(4), spacing: Theme.Spacing.s) {
                    settingsTile("数据健康", systemImage: "heart.text.square") { DataHealthView() }
                    settingsTile("导出分析包", systemImage: "square.and.arrow.up") { ExportView() }
                    settingsTile("备份与恢复", systemImage: "externaldrive") { BackupRestoreView() }
                    settingsTile("回收站", systemImage: "trash") { TrashView() }
                }
                .padding(Theme.Spacing.s)
            }
            .cardStyle()
        }
    }

    private var metricsRow: some View {
        HStack(spacing: Theme.Spacing.l) {
            settingsMetric(title: "有效流水", value: "\(liveTxns.count)", unit: "笔")
            Divider().frame(height: 28)
            settingsMetric(title: "当前账户", value: "\(liveAccounts.count)", unit: "个")
        }
    }

    private func settingsMetric(title: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 20, weight: .semibold))
                    .monospacedDigit()
                Text(unit)
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 偏好

    private var preferencesSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("偏好")
                .font(Theme.Fonts.sectionLabel)
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, Theme.Spacing.xs)

            VStack(spacing: 0) {
                HStack {
                    Text("分类图标")
                        .font(Theme.Fonts.rowTitle)
                    Spacer()
                    Menu {
                        ForEach(IconStyle.allCases) { style in
                            Button {
                                iconStyle = style.rawValue
                                Haptics.selection()
                            } label: {
                                if style.rawValue == iconStyle {
                                    Label(style.displayName, systemImage: "checkmark")
                                } else {
                                    Text(style.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(iconStyleDisplayName)
                                .font(Theme.Fonts.footnote)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(Theme.textSecondary)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("分类图标，当前 \(iconStyleDisplayName)")
                }
                .frame(minHeight: 50)
                .padding(.horizontal, Theme.Spacing.l)

                Divider().padding(.leading, Theme.Spacing.l)

                VStack(alignment: .leading, spacing: 4) {
                    Text("主题色")
                        .font(Theme.Fonts.rowTitle)
                    HStack(spacing: 4) {
                        ForEach(Array(Theme.presets.prefix(4))) { preset in
                            themeDot(preset)
                        }
                    }
                    HStack(spacing: 4) {
                        ForEach(Array(Theme.presets.dropFirst(4))) { preset in
                            themeDot(preset)
                        }
                    }
                }
                .padding(.vertical, Theme.Spacing.s)
                .padding(.horizontal, Theme.Spacing.l)

                Divider().padding(.leading, Theme.Spacing.l)

                toggleRow("还款提醒", isOn: $remindersEnabled)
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

                Divider().padding(.leading, Theme.Spacing.l)

                toggleRow("触感反馈", isOn: $hapticsEnabled)
                    .accessibilityHint("关闭后记账、保存、删除等操作不再震动")

                Divider().padding(.leading, Theme.Spacing.l)

                toggleRow("面容 ID / 密码锁", isOn: $lockEnabled)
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
            .cardStyle()

            Text("提醒包含：贷款与信用卡到期、账单日次日登记、每月 1 号对账、每周日备份；全部为本地通知。开启「面容 ID / 密码锁」后，每次从后台回来都需要验证。")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textTertiary)
                .lineSpacing(2)
                .padding(.horizontal, Theme.Spacing.xs)
        }
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(Theme.Fonts.rowTitle)
            Spacer(minLength: Theme.Spacing.s)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(Theme.accent)
        }
        .frame(minHeight: 50)
        .padding(.horizontal, Theme.Spacing.l)
    }

    // MARK: - 维护与关于

    private var maintenanceSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("维护")
                .font(Theme.Fonts.sectionLabel)
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, Theme.Spacing.xs)
            NavigationLink {
                ResetDataView()
                    .hidesLedgerTabBarOnPush()
            } label: {
                HStack(spacing: Theme.Spacing.m) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 22)
                    Text("初始化数据")
                        .font(Theme.Fonts.rowTitle)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.danger.opacity(0.7))
                }
                .foregroundStyle(Theme.danger)
                .frame(minHeight: 52)
                .padding(.horizontal, Theme.Spacing.l)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .cardStyle()
        }
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("关于")
                .font(Theme.Fonts.sectionLabel)
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, Theme.Spacing.xs)

            VStack(spacing: 0) {
                aboutRow(title: "版本", value: appVersionText)
                Divider().padding(.leading, Theme.Spacing.l)
                aboutRow(title: "数据存储", value: "仅本机，不上传")
            }
            .cardStyle()

            Text("全部数据保存在本机，不联网、无广告、无跟踪。")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, Theme.Spacing.xs)
        }
    }

    private func aboutRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(Theme.Fonts.rowTitle)
            Spacer()
            Text(value)
                .font(Theme.Fonts.footnote)
                .foregroundStyle(Theme.textSecondary)
                .monospacedDigit()
        }
        .frame(minHeight: 50)
        .padding(.horizontal, Theme.Spacing.l)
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
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .opacity(selected ? 1 : 0)
                )
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}