import Foundation

/// 月份胶片拨盘的一格数据（纯 Foundation，零 UI 依赖）。
struct MonthReelItem: Equatable, Identifiable {
    let monthStart: Date
    let title: String
    let expenseMinor: Int64
    let balanceMinor: Int64

    var id: Date { monthStart }
}

/// 「月份胶片拨盘 Month Reel」与固定 Hero 横滑的物理手感纯函数（S-2 锁定方案 + D8-d 动效白皮书）。
/// 所有速度单位统一为 pt/s，`translation + velocity * 0.16` 为松手惯性预测位移。
enum MonthReelMath {
    /// 边界橡皮筋阻尼系数。
    static let rubberBandDamping: Double = 0.28
    /// 松手惯性预测的时间系数（秒）。
    static let velocityPredictionSeconds: Double = 0.16
    /// 胶片带完全展开后的内容高度（pt）。
    static let expandedHeight: Double = 96
    /// 下拉展开自然行程（超过后施加 0.28 橡皮筋阻尼）。
    static let pullTravelLimit: Double = 104
    /// 下拉松手触发展开的预估位移阈值。
    static let openTriggerThreshold: Double = 56

    /// 下拉展开跟手高度：行程内 1:1 跟手，超过 `pullTravelLimit` 后乘 0.28 阻尼。
    static func dampedPullHeight(rawTranslationY: Double) -> Double {
        if rawTranslationY <= 0 {
            return max(rawTranslationY * rubberBandDamping, -28)
        }
        if rawTranslationY <= pullTravelLimit {
            return rawTranslationY
        }
        return pullTravelLimit + (rawTranslationY - pullTravelLimit) * rubberBandDamping
    }

    /// 下拉松手是否展开胶片带：用 `translation + velocity*0.16` 预估落点。
    static func shouldExpandOnRelease(translationY: Double, velocityY: Double) -> Bool {
        let predicted = translationY + velocityY * velocityPredictionSeconds
        return predicted >= openTriggerThreshold
    }

    /// 已展开时再下拉松手：若当前非本月则回本月，并收起胶片带。
    static func shouldCollapseOrResetOnRelease(translationY: Double, velocityY: Double) -> Bool {
        let predicted = translationY + velocityY * velocityPredictionSeconds
        return predicted >= openTriggerThreshold
    }

    /// 胶片水平搓动时的连续位置（以「选中项下标」为 0 基准；手指向左搓 translationX < 0 → 位置向更大下标移动）。
    /// 首尾边界外施加 0.28 橡皮筋阻尼。
    static func continuousPosition(
        selectedIndex: Int,
        translationX: Double,
        cardStep: Double,
        count: Int
    ) -> Double {
        guard count > 1, cardStep > 0 else { return 0 }
        let raw = Double(selectedIndex) - translationX / cardStep
        let maxPos = Double(count - 1)
        if raw < 0 {
            return raw * rubberBandDamping
        }
        if raw > maxPos {
            return maxPos + (raw - maxPos) * rubberBandDamping
        }
        return raw
    }

    /// 松手惯性落点下标：按 `translation + velocity*0.16` 预测后四舍五入吸附到最近月份。
    static func snappedIndex(
        selectedIndex: Int,
        translationX: Double,
        velocityX: Double,
        cardStep: Double,
        count: Int
    ) -> Int {
        guard count > 0 else { return 0 }
        guard cardStep > 0 else { return clampIndex(selectedIndex, count: count) }
        let predictedTravel = translationX + velocityX * velocityPredictionSeconds
        let rawPos = Double(selectedIndex) - predictedTravel / cardStep
        return clampIndex(Int(rawPos.rounded()), count: count)
    }

    static func clampIndex(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return max(0, min(count - 1, index))
    }

    /// 生成从最早记账月（若有，且距今不超过 maxMonths 个月）到当前月的有序月份序列（ oldest → newest ）。
    static func monthStarts(
        earliestTxnDate: Date?,
        now: Date = Date(),
        defaultMonthsBack: Int = 24,
        maxMonths: Int = 60,
        calendar: Calendar = AppCalendar.gregorian
    ) -> [Date] {
        let currentStart = startOfMonth(now, calendar: calendar)
        var startMonth = calendar.date(byAdding: .month, value: -(max(1, defaultMonthsBack) - 1), to: currentStart) ?? currentStart
        if let earliestTxnDate {
            let earliestMonth = startOfMonth(earliestTxnDate, calendar: calendar)
            let earliestAllowed = calendar.date(byAdding: .month, value: -(maxMonths - 1), to: currentStart) ?? startMonth
            if earliestMonth < startMonth {
                startMonth = max(earliestMonth, earliestAllowed)
            }
        }
        var result: [Date] = []
        var cursor = startMonth
        while cursor <= currentStart {
            result.append(cursor)
            guard let next = calendar.date(byAdding: .month, value: 1, to: cursor) else { break }
            cursor = next
        }
        return result
    }

    private static func startOfMonth(_ date: Date, calendar: Calendar) -> Date {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: comps) ?? calendar.startOfDay(for: date)
    }

    /// Hero 2 页横滑松手后落到哪一页（0 = 月总览，1 = 预算与日均可用）。
    static func heroPageOnRelease(currentPage: Int, translationX: Double, velocityX: Double, pageWidth: Double) -> Int {
        let predicted = translationX + velocityX * velocityPredictionSeconds
        if predicted < -max(36, pageWidth * 0.22) { return 1 }
        if predicted > max(36, pageWidth * 0.22) { return 0 }
        return currentPage == 1 ? 1 : 0
    }

    /// 拖动方向锁轴：位移 `max(|dx|, |dy|)` 未达 `minimumThreshold`（默认 2pt 防抖）返回 nil；
    /// 达阈值后 `|dx| > |dy|` 判横向，否则判纵向（对角等距归纵向，防止竖直下拉被斜滑误判成横滑）。
    static func lockDragAxis(dx: Double, dy: Double, minimumThreshold: Double = 2) -> ReelDragAxis? {
        guard max(abs(dx), abs(dy)) >= minimumThreshold else { return nil }
        return abs(dx) > abs(dy) ? .horizontal : .vertical
    }

    /// Hero 跟手连续位置：直接使用完整原始 `translationX`（不扣除阈值），第 1pt 位移立即生效、零死区突跳；
    /// 拖动全程 `basePage` 保持起始页不变，首尾边界沿用 0.28 橡皮筋阻尼。
    static func heroDragPosition(basePage: Int, translationX: Double, pageWidth: Double) -> Double {
        continuousPosition(
            selectedIndex: clampIndex(basePage, count: 2),
            translationX: translationX,
            cardStep: max(pageWidth, 1),
            count: 2
        )
    }
}

/// Hero 拖动锁轴方向（纯 Foundation 枚举，避免 Domain 层引入 SwiftUI `Axis`）。
enum ReelDragAxis: Equatable {
    case horizontal
    case vertical
}

/// 手指拖动速度采样器（pt/s）：只用最近 0.12s 的位移差估算速度，避开 iOS 26 才有的 `DragGesture.Value.velocity`。
/// 纯 Foundation，方便单测验证惯性预测不依赖私有或未公开 API。
struct PanVelocityEstimator {
    private struct Sample {
        let time: TimeInterval
        let value: Double
    }

    private var samples: [Sample] = []
    private let windowSeconds: TimeInterval

    init(windowSeconds: TimeInterval = 0.12) {
        self.windowSeconds = windowSeconds
    }

    mutating func reset() {
        samples.removeAll(keepingCapacity: true)
    }

    mutating func record(time: TimeInterval, value: Double) {
        samples.append(Sample(time: time, value: value))
        while let first = samples.first, time - first.time > windowSeconds * 2 {
            samples.removeFirst()
        }
    }

    var velocityPerSecond: Double {
        guard let last = samples.last else { return 0 }
        guard let reference = samples.first(where: { last.time - $0.time >= windowSeconds * 0.6 }) ?? samples.first,
              last.time - reference.time > 0.001 else { return 0 }
        return (last.value - reference.value) / (last.time - reference.time)
    }
}
