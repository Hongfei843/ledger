import Foundation

/// 外部（截图识别 / 快捷指令 / 相册）带进来的预填值
struct EntrySheetPrefill {
    var amountMinor: Int64? = nil
    var payee: String? = nil
    var note: String? = nil
    var occurredAt: Date? = nil
    var accountId: UUID? = nil
    var hint: String? = nil
    var detectedBankId: String? = nil
    var detectedBankName: String? = nil
    var detectedCardTail: String? = nil
    var detectedAccountTypeRaw: String? = nil
}

extension EntrySheetPrefill {
    init(draft: ScreenshotImportDraft) {
        let hint: String
        if draft.amountMinor == nil {
            hint = "没识别出金额，请手动输入"
        } else if draft.confidence < 0.6 {
            hint = "截图识别置信度较低，请核对金额"
        } else {
            hint = "已从截图识别，请核对"
        }
        self.init(
            amountMinor: draft.amountMinor,
            payee: draft.payee,
            note: nil,
            occurredAt: nil,
            accountId: nil,
            hint: hint,
            detectedBankId: draft.bankId,
            detectedBankName: draft.bankName,
            detectedCardTail: draft.cardTail,
            detectedAccountTypeRaw: draft.paymentAccountTypeRaw
        )
    }
}
