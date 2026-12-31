import SwiftUI

/// 月份胶片拨盘的横向胶片带：居中对齐当前选中月份，两侧相邻月份自然露出半张卡引导搓动。
/// 手感：手指 1:1 跟手搓动（首尾 0.28 橡皮筋）→ 跨格轻刻度触感 → 松手 `translation + velocity*0.16` 惯性预测 →
/// `interpolatingSpring(stiffness: 230, damping: 24)` 吸附落月。零玻璃、零渐变、零阴影。
struct MonthReelView: View {
    let items: [MonthReelItem]
    @Binding var selectedMonth: Date
    var swipeArbiter: TabSwipeArbiter? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 当前位于胶片窗口中心的连续下标（浮点，保证跟手与吸附全程连续不跳帧）。
    @State private var position: Double = 0
    @State private var velocityX = PanVelocityEstimator()
    @State private var lastHapticIndex: Int = -1

    private let cardWidth: CGFloat = 164
    private let cardSpacing: CGFloat = 10

    private var step: Double { Double(cardWidth + cardSpacing) }

    private var selectedIndex: Int {
        guard !items.isEmpty else { return 0 }
        if let exact = items.firstIndex(where: { AppCalendar.gregorian.isDate($0.monthStart, equalTo: selectedMonth, toGranularity: .month) }) {
            return exact
        }
        return MonthReelMath.clampIndex(items.count - 1, count: items.count)
    }

    private var centeredIndex: Int {
        MonthReelMath.clampIndex(Int(position.rounded()), count: items.count)
    }

    private var visibleIndices: [Int] {
        guard !items.isEmpty else { return [] }
        return (0..<items.count).filter { abs(Double($0) - position) <= 3.2 }
    }

    var body: some View {
        ZStack(alignment: .center) {
            Theme.subtleBackground
            VStack {
                sprocketStrip
                Spacer(minLength: 0)
                sprocketStrip
            }
            .padding(.vertical, 5)
            .allowsHitTesting(false)

            ForEach(visibleIndices, id: \.self) { index in
                cardView(at: index, isCentered: index == centeredIndex)
                    .frame(width: cardWidth, height: 68)
                    .offset(x: CGFloat(Double(index) - position) * CGFloat(step))
                    .zIndex(index == centeredIndex ? 2 : 1)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: CGFloat(MonthReelMath.expandedHeight))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(scrubGesture)
        .onAppear {
            position = Double(selectedIndex)
            lastHapticIndex = centeredIndex
        }
        .onChange(of: selectedMonth) { _, _ in
            let target = Double(selectedIndex)
            guard abs(position - target) > 0.001 else { return }
            withAnimation(Theme.Motion.resolved(Theme.Motion.snapReel, reduceMotion: reduceMotion)) {
                position = target
            }
        }
        .accessibilityLabel("月份胶片拨盘")
        .accessibilityValue(DateFormatter.ledgerMonthYear.string(from: selectedMonth))
        .accessibilityHint("左右搓动选择月份，点某个月可直接跳转")
        .accessibilityIdentifier("today.monthReel")
    }

    /// 胶片齿孔用 Canvas 纯 2D 绘制：零固有最小宽度（不会像固定 HStack 子项那样把父容器撑宽），自适应任意屏宽。
    private var sprocketStrip: some View {
        let tickColor = Theme.divider
        return Canvas { context, size in
            let step: CGFloat = 20
            let count = Int(size.width / step)
            let startX = max(6, (size.width - CGFloat(count - 1) * step) / 2)
            for i in 0..<max(0, count) {
                let rect = CGRect(x: startX + CGFloat(i) * step - 4, y: 0, width: 8, height: 3)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(tickColor))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 3)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func cardView(at index: Int, isCentered: Bool) -> some View {
        let item = items[index]
        return Button {
            selectMonth(at: index)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(item.title)
                        .font(Theme.Fonts.footnoteStrong)
                        .foregroundStyle(isCentered ? Theme.accent : Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if index == selectedIndex {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.accent)
                    }
                }
                Text("支出 \(Money.format(item.expenseMinor))")
                    .font(Theme.Fonts.micro)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Text("结余 \(Money.format(item.balanceMinor, showSign: true))")
                    .font(Theme.Fonts.micro)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .padding(.horizontal, Theme.Spacing.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(
                isCentered ? Theme.accentSoft : Theme.cardBackground,
                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(isCentered ? Theme.accent : Theme.hairline, lineWidth: isCentered ? 1 : 0.5)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.title)，支出 \(Money.format(item.expenseMinor))，结余 \(Money.format(item.balanceMinor))")
        .accessibilityAddTraits(isCentered ? .isSelected : [])
        .accessibilityIdentifier("monthReel.card.\(AppCalendar.monthKey(item.monthStart))")
    }

    private var scrubGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .local)
            .onChanged { value in
                swipeArbiter?.childHorizontalActive = true
                velocityX.record(time: value.time.timeIntervalSince1970, value: value.translation.width)
                let next = MonthReelMath.continuousPosition(
                    selectedIndex: selectedIndex,
                    translationX: value.translation.width,
                    cardStep: step,
                    count: items.count
                )
                position = next
                let nearest = MonthReelMath.clampIndex(Int(next.rounded()), count: items.count)
                if nearest != lastHapticIndex {
                    lastHapticIndex = nearest
                    Haptics.selection()
                }
            }
            .onEnded { value in
                let vx = velocityX.velocityPerSecond
                let target = MonthReelMath.snappedIndex(
                    selectedIndex: selectedIndex,
                    translationX: value.translation.width,
                    velocityX: vx,
                    cardStep: step,
                    count: items.count
                )
                commitSelection(targetIndex: target, animatePositionFromCurrent: true)
                velocityX.reset()
                lastHapticIndex = target
                swipeArbiter?.childHorizontalActive = false
            }
    }

    private func selectMonth(at index: Int) {
        let clamped = MonthReelMath.clampIndex(index, count: items.count)
        guard !items.isEmpty else { return }
        if clamped != selectedIndex {
            Haptics.selection()
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            selectedMonth = items[clamped].monthStart
        }
        withAnimation(Theme.Motion.resolved(Theme.Motion.snapReel, reduceMotion: reduceMotion)) {
            position = Double(clamped)
        }
    }

    private func commitSelection(targetIndex: Int, animatePositionFromCurrent: Bool) {
        guard !items.isEmpty else { return }
        if targetIndex != selectedIndex {
            Haptics.selection()
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                selectedMonth = items[targetIndex].monthStart
            }
        }
        let targetPosition = Double(targetIndex)
        if animatePositionFromCurrent {
            withAnimation(Theme.Motion.resolved(Theme.Motion.snapReel, reduceMotion: reduceMotion)) {
                position = targetPosition
            }
        } else {
            position = targetPosition
        }
    }
}
