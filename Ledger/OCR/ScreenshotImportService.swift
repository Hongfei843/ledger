import Foundation
import UIKit

/// 截图 → 草稿：本地 OCR + 规则解析，不联网、不落原图。
enum ScreenshotImportService {
    static func makeDraft(from image: UIImage) async -> ScreenshotImportDraft {
        let lines = await OCRService.recognize(image)
        let parsed = ScreenshotParser.parse(lines: lines)
        return ScreenshotImportDraft(
            amountMinor: parsed.amountMinor,
            payee: parsed.payee,
            confidence: parsed.confidence,
            rawText: parsed.rawText,
            bankId: parsed.payment?.bankId,
            bankName: parsed.payment?.bankName,
            paymentAccountTypeRaw: parsed.payment?.accountType.rawValue,
            cardTail: parsed.payment?.cardTail,
            note: parsed.note
        )
    }

    static func makeDraft(fromImageData data: Data) async -> ScreenshotImportDraft? {
        guard let image = UIImage(data: data) else { return nil }
        return await makeDraft(from: image)
    }

    static func makeDraft(fromFileURL url: URL) async -> ScreenshotImportDraft? {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return await makeDraft(fromImageData: data)
    }

    // MARK: - 统一 CaptureDraft（6 字段 + 字段级置信度）

    static func makeCaptureDraft(from image: UIImage, catalog: CaptureCatalog) async -> CaptureDraft {
        let lines = await OCRService.recognize(image)
        return makeCaptureDraft(from: lines, catalog: catalog)
    }

    static func makeCaptureDraft(fromImageData data: Data, catalog: CaptureCatalog) async -> CaptureDraft? {
        guard let image = UIImage(data: data) else { return nil }
        return await makeCaptureDraft(from: image, catalog: catalog)
    }

    static func makeCaptureDraft(fromFileURL url: URL, catalog: CaptureCatalog) async -> CaptureDraft? {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return await makeCaptureDraft(fromImageData: data, catalog: catalog)
    }

    /// 纯函数：OCR 行 → CaptureDraft（金额 / 商户 / 日期 / 分类 / 账户 / 备注）。
    static func makeCaptureDraft(
        from lines: [OCRLine],
        catalog: CaptureCatalog,
        source: CaptureSource = .screenshot,
        now: Date = Date(),
        duplicateHistory: [ScreenshotFingerprint] = [],
        imageSHA256: String? = nil
    ) -> CaptureDraft {
        let parsed = ScreenshotParser.parse(lines: lines, now: now)
        var draft = CaptureDraft(
            amountMinor: parsed.amountMinor,
            type: .expense,
            payee: parsed.payee,
            occurredAt: parsed.date,
            categoryId: nil,
            accountId: nil,
            note: parsed.note,
            source: source,
            confidence: FieldConfidences(),
            rawText: parsed.rawText,
            warnings: [],
            createdAt: now
        )
        // 有 Vision 置信度时：金额分取「三阶定位分」与「命中原文数字的最低 OCR 置信度」较低者；
        // 原文白名单不通过直接降级 .low + 告警，不让启发式高分覆盖证据缺失。
        // 旧夹具 / 无 OCR 置信度的行仍走既有 parsed.amountConfidence，保持回归 oracle 不变。
        if lines.contains(where: { $0.confidence > 0 }) {
            let evidence = EvidenceConfidenceCalculator.amount(
                amountMinor: parsed.amountMinor,
                rawText: parsed.rawText,
                evidences: lines.map(FieldEvidence.from)
            )
            draft.evidenceSummary = evidence.explanation
            if let score = evidence.score {
                draft.confidence.amount = min(parsed.amountConfidence, score)
            } else {
                draft.confidence.amount = 0
                if parsed.amountMinor != nil {
                    draft.warnings.append("金额未命中原文印出的数字，请手动核对。")
                }
            }
        } else {
            draft.confidence.amount = parsed.amountConfidence
        }
        draft.confidence.payee = parsed.payeeConfidence
        draft.confidence.date = parsed.dateConfidence
        if parsed.date != nil {
            draft.occurredAt = parsed.date
        }

        // 收支方向：默认支出；仅在明确退款状态或「已存入零钱/收款到账/已到账」入账词时判为收入（退款带 isRefund）。
        // 不用「收款」泛词：付款截图里的「收款方：xxx」是商户标签，绝不能误判为收入。
        let isRefundStatus = parsed.transactionStatus == .refund
        if isRefundStatus || OCRTransactionStatus.incomeWords.contains(where: { parsed.rawText.contains($0) }) {
            draft.type = .income
            if isRefundStatus { draft.isRefund = true }
        }

        // 分类：统一规则中枢（已确认/学习规则在 catalog.ruleHubEntries 中随 catalog 传入）+ 按实际收支方向匹配
        let category = TextDraftParser.resolveCategory(
            text: parsed.rawText,
            type: draft.type,
            payee: parsed.payee,
            catalog: catalog,
            fallbackId: catalog.lastCategoryId
        )
        draft.categoryId = category.id
        draft.confidence.category = category.confidence

        // 账户：付款方式（尾号 > 银行 + 卡种 > 平台）
        if let payment = parsed.payment {
            if let matched = matchAccount(payment: payment, accounts: catalog.accounts) {
                draft.accountId = matched.id
                let hasTail = !(payment.cardTail ?? "").isEmpty
                draft.confidence.account = hasTail && matched.cardTail == payment.cardTail ? 0.95 : 0.88
            }
        }
        if draft.accountId == nil {
            draft.accountId = catalog.lastAccountId ?? catalog.accounts.first?.id
            draft.confidence.account = draft.accountId == nil ? 0 : 0.5
        }

        draft.warnings.append(contentsOf: parsed.amountWarnings)
        if !duplicateHistory.isEmpty {
            let current = ScreenshotDuplicateGuard.fingerprint(
                orderID: ScreenshotDuplicateGuard.extractOrderID(from: parsed.rawText),
                amountMinor: parsed.amountMinor,
                payee: parsed.payee,
                occurredAt: parsed.date,
                imageSHA256: imageSHA256
            )
            if let duplicate = ScreenshotDuplicateGuard.check(current, against: duplicateHistory) {
                draft.warnings.append(duplicate.reason + "（仍可点「保存」照常记录）")
            }
        }
        if parsed.amountMinor == nil {
            draft.warnings.append("没识别出金额，请手动填写。")
        }
        if parsed.payee == nil {
            draft.warnings.append("没识别出商户，可以手动填写。")
        }
        if parsed.date == nil {
            draft.warnings.append("没识别出交易时间，默认记为现在。")
        }
        // 截图一律先确认（不满足免确认条件），在确认卡里由用户点头后入账。
        draft.warnings.append("截图识别结果请核对后入账。")
        return draft
    }

    private static func matchAccount(
        payment: DetectedPaymentMethod,
        accounts: [CaptureCatalog.AccountRef]
    ) -> CaptureCatalog.AccountRef? {
        if let tail = payment.cardTail, !tail.isEmpty,
           let byTail = accounts.first(where: { $0.cardTail == tail }) {
            return byTail
        }
        if let bankId = payment.bankId,
           let byBank = accounts.first(where: { $0.bankId == bankId && $0.type == payment.accountType })
            ?? accounts.first(where: { $0.bankId == bankId }) {
            return byBank
        }
        return accounts.first(where: { $0.type == payment.accountType })
    }
}
