import SwiftUI
import Foundation

/// 触感反馈，统一入口，避免各视图散落 UIKit 调用；四种类型各自独立 60ms 节流，防叠加碎震。
enum Haptics {
    static let enabledKey = "feedback.hapticsEnabled"
    /// 同一类型震动的最小触发间隔（60ms）。
    static let minimumInterval: TimeInterval = 0.06

    private static let throttleGate = ThrottleGate()

    private static var isEnabled: Bool {
        (UserDefaults.standard.object(forKey: enabledKey) as? Bool) ?? true
    }

    /// 纯函数节流判定：首次（last 为 nil）、间隔 ≥ 60ms 或时间回拨（now < last）放行，其余拦截。
    static func shouldDeliver(kind: String, now: TimeInterval, last: TimeInterval?) -> Bool {
        guard let last = last else { return true }
        if now < last { return true }
        return now - last >= minimumInterval
    }

    /// 各类型最后放行时间字典，NSLock 保护多线程访问；实例属性挂在私有单例对象上避免全局可变静态变量并发告警。
    private final class ThrottleGate {
        private let lock = NSLock()
        private var lastDelivered: [String: TimeInterval] = [:]

        func allow(kind: String, now: TimeInterval) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard Haptics.shouldDeliver(kind: kind, now: now, last: lastDelivered[kind]) else {
                // 被拦截时不刷新时间戳，避免连续高频触发导致永远饥饿。
                return false
            }
            lastDelivered[kind] = now
            return true
        }
    }

    private static func passesThrottle(kind: String) -> Bool {
        throttleGate.allow(kind: kind, now: ProcessInfo.processInfo.systemUptime)
    }

    static func success() {
        guard isEnabled else { return }
        guard passesThrottle(kind: "success") else { return }
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
    }

    static func warning() {
        guard isEnabled else { return }
        guard passesThrottle(kind: "warning") else { return }
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.warning)
    }

    static func selection() {
        guard isEnabled else { return }
        guard passesThrottle(kind: "selection") else { return }
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
    }

    static func tap() {
        guard isEnabled else { return }
        guard passesThrottle(kind: "tap") else { return }
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }
}
