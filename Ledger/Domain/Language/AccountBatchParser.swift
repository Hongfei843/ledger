import Foundation

/// 账户批量建账 / 批量校准的语义化门面，内部直接委托 `LocalLanguageKernel` 对应模式入口，
/// 同样保证纯 Foundation、纯函数、零联网、严格模式隔离（绝不产 `LedgerItemDraft`）。
enum AccountBatchParser {
    /// 账户批量建账草稿列表（对应 `.accountSetup` 模式；非账户建账话术返回空数组）。
    static func parseSetup(
        _ text: String,
        context: LocalParseContext = LocalParseContext()
    ) -> [AccountSetupDraft] {
        LocalLanguageKernel.parseAccountSetups(text, context: context)
    }

    /// 账户批量校准草稿列表（对应 `.accountCalibration` 模式；当前带符号余额通过 context 注入）。
    static func parseCalibration(
        _ text: String,
        context: LocalParseContext = LocalParseContext()
    ) -> [AccountCalibrationDraft] {
        LocalLanguageKernel.parseAccountCalibrations(text, context: context)
    }

    /// 校准调整差额纯函数：返回写入 `.adjustment` 流水 `amountMinor` 的**带符号**差额（`target - current`），
    /// 差额为 0 时返回 nil；绝不取 abs（`BalanceService` 对 `.adjustment` 是 `balance += txn.amountMinor`）。
    static func calibrationAdjustmentMinor(
        targetSignedMinor: Int64,
        currentSignedMinor: Int64
    ) -> Int64? {
        LocalLanguageKernel.calibrationAdjustmentMinor(
            targetSignedMinor: targetSignedMinor,
            currentSignedMinor: currentSignedMinor
        )
    }
}
