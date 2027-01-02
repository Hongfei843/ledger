import SwiftUI

/// 首页固定月总览 Hero 区（不随下方明细列表滚动）。
/// 包含拍板锁定的 S-2 两件交互：
/// 1. Hero 固定位置内 2 页横滑（第 1 页月总览默认停这页；第 2 页本月预算剩余与日均可用）；
/// 2. 下拉「月份胶片拨盘 Month Reel」（橡皮筋展开、左右搓动、刻度触感、惯性弹簧吸附、非本月「回到本月」）。
struct TodayHeroSection: View {
    @Binding var selectedMonth: Date
    let summary: StatsSummary
    let insightLine: String
    let reelItems: [MonthReelItem]
    let budgetProgress: BudgetProgress?
    let dailyAllowanceMinor: Int64
    let budgetDailyLabel: String
    let onOpenBudget: () -> Void

    var initialReelOpen: Bool = false
    var initialHeroPage: Int = 0
    var swipeArbiter: TabSwipeArbiter? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(Theme.skinIDKey) private var skinIDRaw: String = Theme.defaultSkin.rawValue
    @AppStorage(Theme.accentHexKey) private var accentHexRaw: String = Theme.defaultAccentHex

    @State private var reelOpen = false
    @State private var pullHeight: CGFloat = 0
    @State private var heroPosition: Double = 0
    @State private var heroPage: Int = 0
    @State private var pageWidth: CGFloat = 360
    @State private var activeAxis: ReelDragAxis? = nil
    @State private var velocityX = PanVelocityEstimator()
    @State private var velocityY = PanVelocityEstimator()
    @State private var lastHeroHapticPage = 0

    private var calendar: Calendar { AppCalendar.gregorian }

    private var currentMonthStart: Date {
        AppCalendar.startOfMonth(Date())
    }

    private var isCurrentMonth: Bool {
        calendar.isDate(selectedMonth, equalTo: Date(), toGranularity: .month)
    }

    private var monthTitle: String {
        DateFormatter.ledgerMonthYear.string(from: selectedMonth)
    }

    /// 胶片窗口当前实际可见高度（下拉中跟手变化；展开态为完整胶片高 + 少量橡皮筋拉伸）。
    private var reelVisibleHeight: CGFloat {
        if reelOpen {
            return max(0, CGFloat(MonthReelMath.expandedHeight) + pullHeight)
        }
        return max(0, min(pullHeight, CGFloat(MonthReelMath.expandedHeight)))
    }

    var body: some View {
        let _ = skinIDRaw
        let _ = accentHexRaw
        return VStack(alignment: .leading, spacing: 0) {
            eyebrowRow

            // 不用 if 移除视图：直接对 Animatable 的 frame(height:) 做高度折叠，展开与收起都顺滑不跳变。
            MonthReelView(
                items: reelItems,
                selectedMonth: $selectedMonth,
                swipeArbiter: swipeArbiter
            )
            .frame(maxWidth: .infinity)
            .frame(height: reelVisibleHeight, alignment: .top)
            .clipped()
            .opacity(reelVisibleHeight > 1 ? 1 : 0)
            .allowsHitTesting(reelOpen || pullHeight > 12)

            pagerArea
                .padding(.top, Theme.Spacing.s)
                .simultaneousGesture(heroDragGesture)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.bottom, Theme.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.pageBackground)
        .onAppear {
            let page = min(max(initialHeroPage, 0), 1)
            heroPage = page
            heroPosition = Double(page)
            lastHeroHapticPage = page
            reelOpen = initialReelOpen
        }
    }

    // MARK: - 顶行：月份胶片开关 + 页面圆点 + 回到本月

    private var eyebrowRow: some View {
        HStack(spacing: Theme.Spacing.s) {
            Button {
                toggleReel()
            } label: {
                HStack(spacing: 6) {
                    Text(monthTitle)
                        .font(Theme.Fonts.bodyStrong)
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .lineLimit(1)
                    Image(systemName: reelOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                .padding(.horizontal, Theme.Spacing.m)
                .frame(minHeight: 36)
                .background(Theme.controlBackground, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityLabel("选择月份，当前 \(monthTitle)")
            .accessibilityHint("点开月份胶片拨盘，也可在下方区域下拉展开")
            .accessibilityIdentifier("today.monthPicker")

            Spacer(minLength: Theme.Spacing.s)

            if !isCurrentMonth {
                Button {
                    backToCurrentMonth()
                } label: {
                    Text("回到本月")
                        .font(Theme.Fonts.smallStrong)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 30)
                        .background(Theme.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityIdentifier("today.backToCurrentMonth")
            }

            pageDots
        }
        .frame(minHeight: 44)
    }

    private var pageDots: some View {
        HStack(spacing: 5) {
            ForEach(0..<2, id: \.self) { index in
                Capsule()
                    .fill(index == heroPage ? Theme.accent : Theme.borderStrong)
                    .frame(width: index == heroPage ? 16 : 6, height: 5)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }

    // MARK: - 2 页横滑主体（ZStack + offset 不影响布局高，Dynamic Type 自适应）

    private var pagerArea: some View {
        ZStack(alignment: .topLeading) {
            OverviewHeroPage(
                balanceMinor: summary.balanceMinor,
                incomeMinor: summary.incomeMinor,
                expenseMinor: summary.expenseMinor,
                isCurrentMonth: isCurrentMonth,
                insightLine: insightLine
            )
            .equatable()
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(x: CGFloat(0 - heroPosition) * max(pageWidth, 1))
            .allowsHitTesting(heroPage == 0)

            BudgetHeroPage(
                hasBudget: budgetProgress != nil,
                isOverBudget: budgetProgress?.isOverBudget ?? false,
                remainingMinor: budgetProgress?.remainingMinor ?? 0,
                dailyAllowanceMinor: dailyAllowanceMinor,
                budgetDailyLabel: budgetDailyLabel,
                limitMinor: budgetProgress?.limitMinor ?? 0,
                spentMinor: budgetProgress?.spentMinor ?? 0,
                monthExpenseMinor: summary.expenseMinor,
                monthIncomeMinor: summary.incomeMinor,
                isCurrentMonth: isCurrentMonth,
                onOpenBudget: onOpenBudget
            )
            .equatable()
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(x: CGFloat(1 - heroPosition) * max(pageWidth, 1))
            .allowsHitTesting(heroPage == 1)
        }
        .frame(maxWidth: .infinity)
        .clipped()
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            if width > 0 { pageWidth = width }
        }
    }

    // MARK: - 手势与状态

    private var heroDragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if activeAxis == nil {
                    // 仅 2pt 防抖锁轴；激活后仍用完整原始 dx/dy 计算位移，不扣阈值、第 1pt 无突跳。
                    guard let locked = MonthReelMath.lockDragAxis(dx: dx, dy: dy) else { return }
                    activeAxis = locked
                    velocityX.reset()
                    velocityY.reset()
                    lastHeroHapticPage = heroPage
                }
                velocityX.record(time: value.time.timeIntervalSince1970, value: dx)
                velocityY.record(time: value.time.timeIntervalSince1970, value: dy)

                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    switch activeAxis {
                    case .horizontal:
                        // 拖动全程 heroPage 不变，始终相对起始页 1:1 偏移；首尾由纯函数施加橡皮筋阻尼。
                        heroPosition = MonthReelMath.heroDragPosition(
                            basePage: heroPage,
                            translationX: dx,
                            pageWidth: Double(max(pageWidth, 1))
                        )
                    case .vertical:
                        if reelOpen {
                            let raw = MonthReelMath.dampedPullHeight(rawTranslationY: dy)
                            pullHeight = CGFloat(max(-22, min(raw, 120) * 0.2))
                        } else {
                            let damped = MonthReelMath.dampedPullHeight(rawTranslationY: dy)
                            pullHeight = CGFloat(max(0, min(damped, MonthReelMath.expandedHeight + 12)))
                        }
                    case .none:
                        break
                    }
                }

                if activeAxis == .horizontal {
                    // 仅跨越半页取整边界时给一次轻刻度，不逐帧频繁震动。
                    let near = MonthReelMath.clampIndex(Int(heroPosition.rounded()), count: 2)
                    if near != lastHeroHapticPage {
                        lastHeroHapticPage = near
                        Haptics.selection()
                    }
                }
            }
            .onEnded { value in
                let vx = velocityX.velocityPerSecond
                let vy = velocityY.velocityPerSecond
                switch activeAxis {
                case .horizontal:
                    let target = MonthReelMath.heroPageOnRelease(
                        currentPage: heroPage,
                        translationX: value.translation.width,
                        velocityX: vx,
                        pageWidth: Double(max(pageWidth, 1))
                    )
                    if target != heroPage { Haptics.selection() }
                    heroPage = target
                    lastHeroHapticPage = target
                    withAnimation(Theme.Motion.resolved(.spring(response: 0.34, dampingFraction: 0.88), reduceMotion: reduceMotion)) {
                        heroPosition = Double(target)
                    }
                case .vertical:
                    handleVerticalRelease(translationY: value.translation.height, velocityY: vy)
                case .none:
                    // 未达锁轴阈值的轻点：不改页码，仅把可能存在的极小 pullHeight 归零，保留按钮点击。
                    break
                }
                withAnimation(Theme.Motion.resolved(.spring(response: 0.34, dampingFraction: 0.88), reduceMotion: reduceMotion)) {
                    pullHeight = 0
                }
                velocityX.reset()
                velocityY.reset()
                activeAxis = nil
            }
    }

    private func handleVerticalRelease(translationY: CGFloat, velocityY: Double) {
        if reelOpen {
            let pullDown = MonthReelMath.shouldCollapseOrResetOnRelease(translationY: translationY, velocityY: velocityY)
            let pullUp = translationY < -40
            if pullDown {
                if !isCurrentMonth {
                    // 拍板 S-2：非本月时再下拉一次也可回本月（并收起胶片带）。
                    resetMonthWithoutAnimation(AppCalendar.startOfMonth(Date()))
                }
                withAnimation(Theme.Motion.resolved(.spring(response: 0.34, dampingFraction: 0.88), reduceMotion: reduceMotion)) {
                    reelOpen = false
                }
            } else if pullUp {
                withAnimation(Theme.Motion.resolved(.spring(response: 0.34, dampingFraction: 0.88), reduceMotion: reduceMotion)) {
                    reelOpen = false
                }
            }
        } else if MonthReelMath.shouldExpandOnRelease(translationY: translationY, velocityY: velocityY) {
            Haptics.selection()
            withAnimation(Theme.Motion.resolved(.spring(response: 0.34, dampingFraction: 0.88), reduceMotion: reduceMotion)) {
                reelOpen = true
            }
        }
    }

    private func toggleReel() {
        Haptics.selection()
        withAnimation(Theme.Motion.resolved(.spring(response: 0.34, dampingFraction: 0.88), reduceMotion: reduceMotion)) {
            reelOpen.toggle()
        }
    }

    private func backToCurrentMonth() {
        Haptics.selection()
        resetMonthWithoutAnimation(currentMonthStart)
        withAnimation(Theme.Motion.resolved(.spring(response: 0.34, dampingFraction: 0.88), reduceMotion: reduceMotion)) {
            reelOpen = false
        }
    }

    private func resetMonthWithoutAnimation(_ month: Date) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            selectedMonth = month
        }
    }
}

// MARK: - Equatable 分页子视图（横滑拖动帧只改外层 offset，输入值未变时跳过整页 body 重算）

private struct OverviewHeroPage: View, Equatable {
    let balanceMinor: Int64
    let incomeMinor: Int64
    let expenseMinor: Int64
    let isCurrentMonth: Bool
    let insightLine: String

    var body: some View {
        HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isCurrentMonth ? "本月结余" : "当月结余")
                        .font(Theme.Fonts.smallStrong)
                        .foregroundStyle(Theme.textSecondary)
                    LedgerNumericText(minor: balanceMinor, size: 38)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                LedgerMetricStrip(
                    leftTitle: "收入",
                    leftValue: Money.format(incomeMinor),
                    rightTitle: "支出",
                    rightValue: Money.format(expenseMinor)
                )

                Text(insightLine)
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 16, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .contain)
    }
}

private struct BudgetHeroPage: View, Equatable {
    let hasBudget: Bool
    let isOverBudget: Bool
    let remainingMinor: Int64
    let dailyAllowanceMinor: Int64
    let budgetDailyLabel: String
    let limitMinor: Int64
    let spentMinor: Int64
    let monthExpenseMinor: Int64
    let monthIncomeMinor: Int64
    let isCurrentMonth: Bool
    let onOpenBudget: () -> Void

    /// 闭包每次父视图求值可能新建，不参与相等性比较，否则 `.equatable()` 永远失效。
    static func == (lhs: BudgetHeroPage, rhs: BudgetHeroPage) -> Bool {
        lhs.hasBudget == rhs.hasBudget
            && lhs.isOverBudget == rhs.isOverBudget
            && lhs.remainingMinor == rhs.remainingMinor
            && lhs.dailyAllowanceMinor == rhs.dailyAllowanceMinor
            && lhs.budgetDailyLabel == rhs.budgetDailyLabel
            && lhs.limitMinor == rhs.limitMinor
            && lhs.spentMinor == rhs.spentMinor
            && lhs.monthExpenseMinor == rhs.monthExpenseMinor
            && lhs.monthIncomeMinor == rhs.monthIncomeMinor
            && lhs.isCurrentMonth == rhs.isCurrentMonth
    }

    var body: some View {
        HeroCard {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                if hasBudget {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isOverBudget ? (isCurrentMonth ? "本月预算已超出" : "当月预算已超出") : (isCurrentMonth ? "本月预算剩余" : "当月预算剩余"))
                            .font(Theme.Fonts.smallStrong)
                            .foregroundStyle(Theme.textSecondary)
                        LedgerNumericText(minor: remainingMinor, size: 38)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    LedgerMetricStrip(
                        leftTitle: budgetDailyLabel,
                        leftValue: Money.format(dailyAllowanceMinor),
                        rightTitle: "预算总额",
                        rightValue: Money.format(limitMinor)
                    )

                    Text("已用 \(Money.format(spentMinor)) · 左右滑回看月总览")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 16, alignment: .topLeading)
                } else {
                    HStack(alignment: .center, spacing: Theme.Spacing.m) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("给本月设个预算")
                                .font(Theme.Fonts.cardTitle)
                                .foregroundStyle(.primary)
                            Text("设好总预算后，这里会显示剩余额度与每天可用。")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: Theme.Spacing.s)
                        Button {
                            onOpenBudget()
                        } label: {
                            Text("去设置")
                                .font(Theme.Fonts.smallStrong)
                                .foregroundStyle(Theme.accent)
                                .padding(.horizontal, Theme.Spacing.m)
                                .frame(minHeight: 36)
                                .background(Theme.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }

                    LedgerMetricStrip(
                        leftTitle: "本月支出",
                        leftValue: Money.format(monthExpenseMinor),
                        rightTitle: "本月收入",
                        rightValue: Money.format(monthIncomeMinor)
                    )

                    Text("向右滑回看月总览")
                        .font(Theme.Fonts.small)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 16, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .accessibilityElement(children: .contain)
    }
}
