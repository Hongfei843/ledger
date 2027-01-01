import Foundation

/// 编辑已有流水前的字段快照：撤销时恢复金额 / 分类 / 账户 / 备注等可编辑字段。
/// 与整笔软删不同，只回退这次编辑，不产生回收站记录；纯逻辑，方便单测。
struct TxnEditSnapshot: Equatable {
    let type: TxnType
    let amountMinor: Int64
    let accountId: UUID
    let counterAccountId: UUID?
    let categoryId: UUID?
    let note: String?
    let payee: String?
    let occurredAt: Date
    let isReimbursable: Bool
    let claimId: UUID?
    let isCategoryLocked: Bool

    init(txn: Txn) {
        self.type = txn.type
        self.amountMinor = txn.amountMinor
        self.accountId = txn.accountId
        self.counterAccountId = txn.counterAccountId
        self.categoryId = txn.categoryId
        self.note = txn.note
        self.payee = txn.payee
        self.occurredAt = txn.occurredAt
        self.isReimbursable = txn.isReimbursable
        self.claimId = txn.claimId
        self.isCategoryLocked = txn.isCategoryLocked
    }

    func apply(to txn: Txn) {
        txn.type = type
        txn.amountMinor = amountMinor
        txn.accountId = accountId
        txn.counterAccountId = counterAccountId
        txn.categoryId = categoryId
        txn.note = note
        txn.payee = payee
        txn.occurredAt = occurredAt
        txn.isReimbursable = isReimbursable
        txn.claimId = claimId
        txn.isCategoryLocked = isCategoryLocked
        txn.updatedAt = Date()
    }
}
