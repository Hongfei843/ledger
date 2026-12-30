import Foundation
import QuartzCore
import SwiftUI

/// 轻量运行时计时：只记录「一次交互从点击到这一帧提交完成」的耗时，
/// 用于在真机上判断卡顿是渲染问题还是数据问题（batch 58 起）。
///
/// 设计约束：
/// - 只在主线程读写，不加锁；
/// - 环形缓冲只保留最近 20 次，常驻内存可忽略；
/// - 不写文件、不上报，随进程消失。
final class PerfMetricsStore: ObservableObject {
    /// 一次交互的耗时（毫秒）
    struct Sample: Identifiable {
        let id = UUID()
        let label: String
        let milliseconds: Double
        let at: Date
    }

    static let capacity = 20

    @Published private(set) var samples: [Sample] = []

    func record(_ label: String, seconds: CFTimeInterval) {
        guard seconds.isFinite, seconds >= 0 else { return }
        samples.append(Sample(label: label, milliseconds: seconds * 1000, at: Date()))
        if samples.count > Self.capacity {
            samples.removeFirst(samples.count - Self.capacity)
        }
    }

    func last(_ label: String) -> Double? {
        samples.last(where: { $0.label == label })?.milliseconds
    }

    func peak(_ label: String) -> Double? {
        samples.filter { $0.label == label }.map(\.milliseconds).max()
    }

    func average(_ label: String) -> Double? {
        let values = samples.filter { $0.label == label }.map(\.milliseconds)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    func reset() {
        samples.removeAll()
    }
}

/// 全局单例入口：页面用 `@ObservedObject var perf = PerfMetrics.store` 订阅读数变化。
enum PerfMetrics {
    static let store = PerfMetricsStore()

    static func record(_ label: String, seconds: CFTimeInterval) {
        store.record(label, seconds: seconds)
    }

    static func last(_ label: String) -> Double? { store.last(label) }
    static func peak(_ label: String) -> Double? { store.peak(label) }
    static func average(_ label: String) -> Double? { store.average(label) }
    static func reset() { store.reset() }

    /// 把「这一帧提交完成」作为结束点：CATransaction 的 completion 在当前帧提交后触发，
    /// 比单纯测量 state 赋值耗时更接近用户感知到的延迟。
    static func measureFrameCommit(_ label: String, _ work: () -> Void) {
        let start = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            record(label, seconds: CACurrentMediaTime() - start)
        }
        work()
        CATransaction.commit()
    }
}
