import SwiftUI

/// 首页固定月总览 Hero 区（不随下方明细列表滚动）。
/// 包含拍板锁定的 S-2 两件交互：
/// 1. Hero 固定位置内 2 页横滑（第 1 页月总览默认停这页；第 2 页本月预算剩余与日均可用）；
/// 2. 下拉「月份胶片拨盘 Month Reel」（0.28 橡皮筋展开、左右搓动、刻度触感、惯性弹簧吸附、非本月「回到本月」）。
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

    @State private var reelOpen = false
    @State private var pullHeight: CGFloat = 0
    @State private var heroPosition: Double = 0
    @State private var heroPage: Int = 0
    @State private var pageWidth: CGFloat = 360
    @State private var activeAxis: Axis? = nil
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
        VStack(alignment: .leading, spacing: 0) {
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
            overviewPage
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(x: CGFloat(0 - heroPosition) * max(pageWidth, 1))
                .allowsHitTesting(heroPage == 0)

            budgetPage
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

    private var overviewPage: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isCurrentMonth ? "本月结余" : "当月结余")
                    .font(Theme.Fonts.smallStrong)
                    .foregroundStyle(Theme.textSecondary)
                LedgerNumericText(minor: summary.balanceMinor, size: 38)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            metricsStrip(
                leftTitle: "收入",
                leftValue: Money.format(summary.incomeMinor),
                rightTitle: "支出",
                rightValue: Money.format(summary.expenseMinor)
            )

            Text(insightLine)
                .font(Theme.Fonts.small)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 16, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var budgetPage: some View {
        if let progress = budgetProgress {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(progress.isOverBudget ? (isCurrentMonth ? "本月预算已超出" : "当月预算已超出") : (isCurrentMonth ? "本月预算剩余" : "当月预算剩余"))
                        .font(Theme.Fonts.smallStrong)
                        .foregroundStyle(Theme.textSecondary)
                    LedgerNumericText(minor: progress.remainingMinor, size: 38)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                metricsStrip(
                    leftTitle: budgetDailyLabel,
                    leftValue: Money.format(dailyAllowanceMinor),
                    rightTitle: "预算总额",
                    rightValue: Money.format(progress.limitMinor)
                )

                Text("已用 \(Money.format(progress.spentMinor)) · 左右滑回看月总览")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 16, alignment: .leading)
            }
            .accessibilityElement(children: .contain)
        } else {
            VStack(alignment: .leading, spacing: Theme.Spacing.s) {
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

                metricsStrip(
                    leftTitle: "本月支出",
                    leftValue: Money.format(summary.expenseMinor),
                    rightTitle: "本月收入",
                    rightValue: Money.format(summary.incomeMinor)
                )

                Text("向右滑回看月总览")
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.textTertiary)
                    .frame(minHeight: 16, alignment: .leading)
            }
            .accessibilityElement(children: .contain)
        }
    }

    /// 收入/支出（或日均/总额）指标带：用对比已拉开的 `subtleBackground` 实底面，左右竖分隔用 `LedgerHairline`。
    private func metricsStrip(leftTitle: String, leftValue: String, rightTitle: String, rightValue: String) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            stripMetric(title: leftTitle, value: leftValue)
            LedgerHairline(axis: .vertical, length: 28)
            stripMetric(title: rightTitle, value: rightValue)
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.xs)
        .background(Theme.subtleBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
    }

    private func stripMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(Theme.Fonts.micro)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            Text(value)
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 手势与状态

    private var heroDragGesture: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .local)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if activeAxis == nil {
                    guard max(abs(dx), abs(dy)) >= 10 else { return }
                    activeAxis = abs(dx) > abs(dy) ? .horizontal : .vertical
                    velocityX.reset()
                    velocityY.reset()
                }
                velocityX.record(time: value.time.timeIntervalSince1970, value: dx)
                velocityY.record(time: value.time.timeIntervalSince1970, value: dy)

                switch activeAxis {
                case .horizontal:
                    swipeArbiter?.childHorizontalActive = true
                    let pos = MonthReelMath.continuousPosition(
                        selectedIndex: heroPage,
                        translationX: dx,
                        cardStep: Double(max(pageWidth, 1)),
                        count: 2
                    )
                    heroPosition = pos
                    let near = MonthReelMath.clampIndex(Int(pos.rounded()), count: 2)
                    if near != lastHeroHapticPage {
                        lastHeroHapticPage = near
                        Haptics.selection()
                    }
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
                    withAnimation(Theme.Motion.resolved(Theme.Motion.springStandard, reduceMotion: reduceMotion)) {
                        heroPosition = Double(target)
                    }
                case .vertical:
                    handleVerticalRelease(translationY: value.translation.height, velocityY: vy)
                case .none:
                    break
                }
                withAnimation(Theme.Motion.resolved(Theme.Motion.snapReel, reduceMotion: reduceMotion)) {
                    pullHeight = 0
                }
                velocityX.reset()
                velocityY.reset()
                activeAxis = nil
                swipeArbiter?.childHorizontalActive = false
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
                withAnimation(Theme.Motion.resolved(Theme.Motion.snapReel, reduceMotion: reduceMotion)) {
                    reelOpen = false
                }
            } else if pullUp {
                withAnimation(Theme.Motion.resolved(Theme.Motion.snapReel, reduceMotion: reduceMotion)) {
                    reelOpen = false
                }
            }
        } else if MonthReelMath.shouldExpandOnRelease(translationY: translationY, velocityY: velocityY) {
            Haptics.selection()
            withAnimation(Theme.Motion.resolved(Theme.Motion.snapReel, reduceMotion: reduceMotion)) {
                reelOpen = true
            }
        }
    }

    private func toggleReel() {
        Haptics.selection()
        withAnimation(Theme.Motion.resolved(Theme.Motion.snapReel, reduceMotion: reduceMotion)) {
            reelOpen.toggle()
        }
    }

    private func backToCurrentMonth() {
        Haptics.selection()
        resetMonthWithoutAnimation(currentMonthStart)
        withAnimation(Theme.Motion.resolved(Theme.Motion.snapReel, reduceMotion: reduceMotion)) {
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
