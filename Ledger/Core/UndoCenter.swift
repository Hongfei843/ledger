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
    @Published private(set) var pending: Entry?

    func registerSoftDeletedTxns(_ ids: [UUID], message: String) {
        guard !ids.isEmpty else { return }
        pending = Entry(message: message, txnIds: ids)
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
