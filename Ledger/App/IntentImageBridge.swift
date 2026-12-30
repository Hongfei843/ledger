import Foundation

/// 快捷指令 IntentFile 内存直传桥（docs39 §1.1 / docs43 DEF-10）：
/// 零联网、零磁盘落原图、一次性消费；只有内存直传缺失时才回退「轻账」目录扫描。
enum IntentImageBridge {
    static let maxBytes = 15 * 1024 * 1024

    private static let lock = NSLock()
    private static var pending: (id: UUID, data: Data)?

    /// 空数据或超大图片直接拒绝，避免把内存打爆或误触发无效识别。
    @discardableResult
    static func enqueue(_ data: Data, id: UUID = UUID()) -> Bool {
        guard !data.isEmpty, data.count <= maxBytes else { return false }
        lock.lock()
        defer { lock.unlock() }
        pending = (id, data)
        return true
    }

    /// 取走并清空；重复调用不会重复处理同一张截图。
    static func take() -> (id: UUID, data: Data)? {
        lock.lock()
        defer { lock.unlock() }
        let current = pending
        pending = nil
        return current
    }

    static func clear() {
        lock.lock()
        defer { lock.unlock() }
        pending = nil
    }
}
