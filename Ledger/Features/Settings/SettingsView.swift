import SwiftUI
import SwiftData
import UIKit

struct SettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var txns: [Txn]
    @Query private var accounts: [Account]
    @Query private var loans: [Loan]
    @Query private var scheduleItems: [LoanScheduleItem]
    @Query private var recurringRules: [RecurringRule]
    @Query private var claims: [Claim]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(CategoryIcon.styleKey) private var iconStyle: String = IconStyle.symbol.rawValue
    @AppStorage(Theme.accentHexKey) private var accentHex: String = Theme.defaultAccentHex
    @AppStorage(Theme.skinIDKey) private var skinIDRaw: String = Theme.defaultSkin.rawValue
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
            VStack(spacing: 0) {
                // 顶栏固定在状态栏下方：常驻 Tab 页滚动后内容不再钻到状态栏下面。
                settingsHeader
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.xs)
                    .padding(.bottom, Theme.Spacing.xs)

                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                        brandRow
                        skinSection

                        quietListSection("记账与预算") {
                            settingsRow("账本管理", systemImage: "books.vertical") { BookManageView() }
                            settingsRow("分类管理", systemImage: "square.grid.2x2") { CategoryManageView() }
                            settingsRow("常用组合", systemImage: "bolt") { QuickTemplateListView() }
                            settingsRow("周期记账", systemImage: "repeat") { RecurringListView() }
                            settingsRow("预算", systemImage: "gauge.with.dots.needle.50percent", showsSeparator: false) { BudgetView() }
                        }

                        quietListSection("导入与核对") {
                            settingsRow("截图记账", systemImage: "text.viewfinder") { ScreenshotGuideView() }
                            settingsRow("导入账单", systemImage: "square.and.arrow.down", accessibilityID: "settings.importEntry") { ImportView() }
                            settingsRow("账单比对", systemImage: "checklist", showsSeparator: false) { BillCompareView() }
                        }

                        quietListSection("资产与计划") {
                            settingsRow("资金计划", systemImage: "calendar") { CashFlowPlanView() }
                            settingsRow("对账", systemImage: "checkmark.circle") { ReconciliationView() }
                            settingsRow("借入借出", systemImage: "arrow.left.arrow.right", showsSeparator: false) { DebtListView() }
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
            .revealsLedgerTabBarOnRoot()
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
                // 2026-12-23 用户反馈旧宣传语「把每一笔记成确定性」已过时：
                // 现在产品定位是「个人财务管理大脑」——不只是记下来，还要替用户把账想明白。
                Text("一本会思考的账")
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
        // 与卡片左缘同一条 16pt 页边距，不再额外右缩 4pt
    }

    // MARK: - 多配色皮肤

    /// 2.0 多配色皮肤切换：皮肤换整套表面/描边/字体气质 token（不改布局骨架），并带入该皮肤推荐强调色；
    /// 下方「主题色」色点仍可在任意皮肤内微调强调色。
    private var skinSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("外观皮肤")
                .font(Theme.Fonts.sectionLabel)
                .foregroundStyle(Theme.textSecondary)
            let currentSkin = ThemeSkin(rawValue: skinIDRaw) ?? Theme.defaultSkin
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: Theme.Spacing.m), GridItem(.flexible(), spacing: Theme.Spacing.m)],
                spacing: Theme.Spacing.m
            ) {
                ForEach(ThemeSkin.allCases) { skin in
                    let selected = currentSkin == skin
                    Button {
                        selectSkin(skin)
                    } label: {
                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            HStack(spacing: Theme.Spacing.xs) {
                                RoundedRectangle(cornerRadius: Theme.Radius.xs, style: .continuous)
                                    .fill(Color(hex: skin.lightPalette.page))
                                    .frame(width: 26, height: 26)
                                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xs).strokeBorder(Color(hex: skin.lightPalette.hairline), lineWidth: 0.5))
                                RoundedRectangle(cornerRadius: Theme.Radius.xs, style: .continuous)
                                    .fill(Color(hex: skin.lightPalette.card))
                                    .frame(width: 26, height: 26)
                                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.xs).strokeBorder(Color(hex: skin.lightPalette.hairline), lineWidth: 0.5))
                                Circle()
                                    .fill(Color(hexString: skin.defaultAccentHex))
                                    .frame(width: 22, height: 22)
                                Spacer(minLength: 0)
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                            Text(skin.displayName)
                                .font(Theme.Fonts.smallStrong)
                                .foregroundStyle(selected ? Theme.accent : Color.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Text(skin.subtitle)
                                .font(Theme.Fonts.micro)
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .padding(Theme.Spacing.m)
                        .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
                        .background(
                            selected ? Theme.accentSoft : Theme.cardBackground,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                                .strokeBorder(selected ? Theme.accent : Theme.hairline, lineWidth: selected ? 1.5 : 0.5)
                                .allowsHitTesting(false)
                        }
                        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("皮肤：\(skin.displayName)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("settings.skin.\(skin.rawValue)")
                }
            }
        }
    }

    private func selectSkin(_ skin: ThemeSkin) {
        guard (ThemeSkin(rawValue: skinIDRaw) ?? Theme.defaultSkin) != skin else { return }
        Haptics.selection()
        withAnimation(Theme.Motion.resolved(Theme.Motion.springStandard, reduceMotion: reduceMotion)) {
            skinIDRaw = skin.rawValue
            accentHex = skin.defaultAccentHex
        }
    }

    // MARK: - 安静列表分区（2.0：分隔线用显式 LedgerHairline，绝不放在 overlay 里用裸 Divider）

    private func quietListSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text(title)
                .font(Theme.Fonts.sectionLabel)
                .foregroundStyle(Theme.textSecondary)
            VStack(spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardStyle()
        }
    }

    private func settingsRow<Destination: View>(
        _ title: String,
        systemImage: String,
        showsSeparator: Bool = true,
        accessibilityID: String? = nil,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        VStack(spacing: 0) {
            NavigationLink {
                destination()
                    .hidesLedgerTabBarOnPush()
            } label: {
                HStack(spacing: Theme.Spacing.m) {
                    Image(systemName: systemImage)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 26)
                    Text(title)
                        .font(Theme.Fonts.rowTitle)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: Theme.Spacing.s)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, Theme.Spacing.l)
                .frame(minHeight: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityIdentifier(accessibilityID ?? "settings.row.\(title)")

            if showsSeparator {
                LedgerHairline(leading: Theme.Spacing.l + 26 + Theme.Spacing.m)
            }
        }
    }

    // MARK: - 数据

    private var dataSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("数据")
                .font(Theme.Fonts.sectionLabel)
                .foregroundStyle(Theme.textSecondary)

            VStack(spacing: 0) {
                metricsRow
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, Theme.Spacing.m)
                    .padding(.bottom, Theme.Spacing.s)
                LedgerHairline(leading: Theme.Spacing.l)
                VStack(spacing: 0) {
                    settingsRow("数据健康", systemImage: "heart.text.square") { DataHealthView() }
                    settingsRow("导出分析包", systemImage: "square.and.arrow.up") { ExportView() }
                    settingsRow("备份与恢复", systemImage: "externaldrive") { BackupRestoreView() }
                    settingsRow("回收站", systemImage: "trash", showsSeparator: false) { TrashView() }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .cardStyle()
        }
    }

    private var metricsRow: some View {
        HStack(spacing: Theme.Spacing.l) {
            settingsMetric(title: "有效流水", value: "\(liveTxns.count)", unit: "笔")
            LedgerHairline(axis: .vertical, length: 28)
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

            VStack(spacing: 0) {
                HStack(spacing: Theme.Spacing.m) {
                    Text("分类图标")
                        .font(Theme.Fonts.rowTitle)
                    Spacer(minLength: Theme.Spacing.s)
                    iconStyleSwitch
                }
                .frame(minHeight: 50)
                .padding(.horizontal, Theme.Spacing.l)

                LedgerHairline(leading: Theme.Spacing.l)

                VStack(alignment: .leading, spacing: 2) {
                    Text("主题色")
                        .font(Theme.Fonts.rowTitle)
                    // 8 个色点排成一行（每格等宽 44pt 热区），不再折成两行
                    HStack(spacing: 0) {
                        ForEach(Theme.presets) { preset in
                            themeDot(preset)
                        }
                    }
                }
                .padding(.vertical, Theme.Spacing.s)
                .padding(.horizontal, Theme.Spacing.l)

                LedgerHairline(leading: Theme.Spacing.l)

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
                                rules: recurringRules,
                                claims: claims
                            )
                        }
                    }

                LedgerHairline(leading: Theme.Spacing.l)

                toggleRow("触感反馈", isOn: $hapticsEnabled)
                    .accessibilityHint("关闭后记账、保存、删除等操作不再震动")

                LedgerHairline(leading: Theme.Spacing.l)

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

            Text("提醒包含：贷款与信用卡到期、账单日次日登记、每月 1 号对账、每周日备份，以及报销单里手动设置的「3 天后跟进」；全部为本地通知。开启「面容 ID / 密码锁」后，每次从后台回来都需要验证。")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textTertiary)
                .lineSpacing(2)
        }
    }

    /// 分类图标风格：线条图标 ⇄ Emoji 左右两段直接点，不再收进下拉菜单（1.0.527，用户反馈「收进菜单多一步」）。
    /// 两段都在同一胶囊里，选中段用主题浅底 + 主题色字，一眼看出当前风格与可切换的另一边。
    private var iconStyleSwitch: some View {
        HStack(spacing: 2) {
            ForEach(IconStyle.allCases) { style in
                let selected = style.rawValue == iconStyle
                Button {
                    guard !selected else { return }
                    iconStyle = style.rawValue
                    Haptics.selection()
                } label: {
                    Text(style.displayName)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                        .padding(.horizontal, 12)
                        // 视觉胶囊 36pt 高，外层透明命中区扩到 44pt（审查 P1：36pt 不是 44pt 热区）。
                        .frame(height: 36)
                        .background {
                            if selected {
                                Capsule().fill(Theme.accentSoft)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("分类图标：\(style.displayName)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.controlBackground, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.divider, lineWidth: 0.5))
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(Theme.Fonts.rowTitle)
            Spacer(minLength: Theme.Spacing.s)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(Theme.accent)
                .accessibilityLabel(title)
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

            VStack(spacing: 0) {
                aboutRow(title: "版本", value: appVersionText)
                LedgerHairline(leading: Theme.Spacing.l)
                aboutRow(title: "数据存储", value: "仅本机，不上传")
            }
            .cardStyle()

            Text("全部数据保存在本机，不联网、无广告、无跟踪。")
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textTertiary)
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
            withAnimation(Theme.Motion.resolved(Theme.Motion.springStandard, reduceMotion: reduceMotion)) {
                accentHex = hex
            }
            Haptics.selection()
        } label: {
            ZStack {
                Circle()
                    .fill(Color(hex: preset.hex))
                    .frame(width: 26, height: 26)
                // 选中态在彩色点外再画一圈可见外环（原实现白勾画在浅色柠檬点上几乎看不见）
                Circle()
                    .strokeBorder(selected ? Theme.accent : Color.clear, lineWidth: 2)
                    .frame(width: 32, height: 32)
                if selected {
                    Circle()
                        .fill(Color(hex: preset.hex))
                        .frame(width: 24, height: 24)
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(contrastCheckmarkColor(on: preset.hex))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func contrastCheckmarkColor(on hex: UInt32) -> Color {
        let ui = UIColor(hex: hex)
        let white = UIColor.white
        return ui.contrastRatio(against: white) >= 3.5 ? .white : Color(hex: 0x222624)
    }
}