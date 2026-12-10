import Foundation

/// 备份解码时的占位标记。
///
/// 旧备份或半损坏的备份可能缺 `bookId`。以前宽容解码会 `?? UUID()` 现造一个随机账本 ID，
/// 恢复后这些记录不属于任何账本，界面上就是「数据丢了」。
/// 现在统一落到这个哨兵值上，`BackupService.restore` 会把它们并到默认账本，保证不留孤儿。
enum BackupSentinel {
    /// 全零 UUID 的末四位写成 B00C，方便在日志与断点里一眼认出是「缺 bookId」。
    static let missingBookId = UUID(uuidString: "00000000-0000-0000-0000-00000000B00C")!
}
