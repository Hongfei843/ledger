import SwiftUI

/// 跨页面撤销中心。
///
/// 由来（K23）：明细页删除会连带软删退款，但 toast 属于列表页，详情页删完就 dismiss，
/// 于是「列表页能撤销、详情页不能」——同一个动作两条路径两种命运。
/// 现在详情页只负责登记「软删了哪些流水」，列表页把它变成一条带「撤销」的 toast。
@MainActor
final class UndoCenter: ObservableObject {
    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let message: String
        let txnIds: [UUID]
    }

    static let shared = UndoCenter()

    /// 待列表页接管的一条撤销记录。列表页消费后置空，避免重复弹出。
    /// 通用撤销动作：软删的预算 / 周期 / 常用组合、借款结清、报销提交/关闭、编辑流水快照等。
    /// 由根视图统一显示 5 秒撤销条；闭包在关闭或撤销时只保留一个，新的动作会替换旧的。
    struct ActionEntry: Identifiable {
        let id = UUID()
        let message: String
        let undoTitle: String
        let action: @MainActor () -> Void
    }

    @Published private(set) var pending: Entry?
    @Published private(set) var action: ActionEntry?
    private var dismissTask: Task<Void, Never>?

    func registerSoftDeletedTxns(_ ids: [UUID], message: String) {
        guard !ids.isEmpty else { return }
        pending = Entry(message: message, txnIds: ids)
    }

    /// 登记一条跨页 5 秒撤销动作；超时自动消失，不执行。
    func offer(
        message: String,
        undoTitle: String = "撤销",
        duration: TimeInterval = 5,
        action: @escaping @MainActor () -> Void
    ) {
        dismissTask?.cancel()
        let entry = ActionEntry(message: message, undoTitle: undoTitle, action: action)
        self.action = entry
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if self?.action?.id == entry.id {
                self?.action = nil
            }
        }
    }

    /// 取走当前撤销动作并清空；保证同一动作只执行一次。
    func consumeAction() -> ActionEntry? {
        dismissTask?.cancel()
        dismissTask = nil
        defer { action = nil }
        return action
    }

    func clearAction() {
        dismissTask?.cancel()
        dismissTask = nil
        action = nil
    }

    /// 取走并清空，保证同一条记录只弹一次。
    func consume() -> Entry? {
        defer { pending = nil }
        return pending
    }

    func clear() {
        pending = nil
    }
}
