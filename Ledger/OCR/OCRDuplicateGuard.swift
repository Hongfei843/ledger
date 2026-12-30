import Foundation

/// 截图重复识别候选判定（docs39 §2.2 / docs43 §4.1 R6）：只提示、绝不自动丢，金额不作主键。
struct ScreenshotFingerprint: Equatable {
    let orderID: String?
    let amountMinor: Int64?
    let payeeKey: String?
    /// 交易时间分钟桶（epoch 分钟），用于同场景时间窗软提示。
    let minuteBucket: Int?
    let imageSHA256: String?

    var hasOrderID: Bool { orderID != nil }
}

struct ScreenshotDuplicateCandidate: Equatable {
    enum Kind: Equatable {
        case identicalOrderID
        case identicalImage
        case samePayeeAmountWindow
    }

    let kind: Kind
    let prior: ScreenshotFingerprint
    let reason: String
}

enum ScreenshotDuplicateGuard {
    /// 时间窗：±5 分钟（同场景连续截图最容易重复识别）。
    static let windowMinutes = 5

    /// 订单号归一化：只留字母数字，至少 10 字符才算强判重依据。
    static func normalizeOrderID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let compact = raw.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return compact.count >= 10 ? compact : nil
    }

    static func payeeKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .filter { !$0.isWhitespace && !$0.isPunctuation }
        return key.isEmpty ? nil : key
    }

    static func minuteBucket(_ date: Date?, calendar: Calendar = AppCalendar.gregorian) -> Int? {
        guard let date else { return nil }
        return Int(date.timeIntervalSince1970) / 60
    }

    static func fingerprint(
        orderID rawOrderID: String?,
        amountMinor: Int64?,
        payee rawPayee: String?,
        occurredAt: Date?,
        imageSHA256: String? = nil,
        calendar: Calendar = AppCalendar.gregorian
    ) -> ScreenshotFingerprint {
        ScreenshotFingerprint(
            orderID: normalizeOrderID(rawOrderID),
            amountMinor: amountMinor,
            payeeKey: payeeKey(rawPayee),
            minuteBucket: minuteBucket(occurredAt, calendar: calendar),
            imageSHA256: imageSHA256
        )
    }

    /// 从识别原文里抽订单号（仅用于判重，不参与金额打分）。
    static func extractOrderID(from text: String) -> String? {
        for keyword in ["订单号", "交易单号", "流水号", "交易号"] {
            guard let range = text.range(of: keyword) else { continue }
            let tail = text[range.upperBound...]
            guard let match = tail.range(of: #"[A-Za-z0-9\-_]{10,}"#, options: .regularExpression) else { continue }
            if let id = normalizeOrderID(String(tail[match])) { return id }
        }
        return nil
    }

    /// 从历史候选中找最可信的一条重复提示；强判重（订单号 / 同图哈希）优先于软提示。
    static func check(
        _ current: ScreenshotFingerprint,
        against history: [ScreenshotFingerprint]
    ) -> ScreenshotDuplicateCandidate? {
        for prior in history {
            if let orderID = current.orderID, orderID == prior.orderID {
                return ScreenshotDuplicateCandidate(
                    kind: .identicalOrderID, prior: prior, reason: "这张截图和上一张的订单号相同，可能已经记过。"
                )
            }
            if let hash = current.imageSHA256, !hash.isEmpty, hash == prior.imageSHA256 {
                return ScreenshotDuplicateCandidate(
                    kind: .identicalImage, prior: prior, reason: "这张图和刚识别过的截图相同，可能已经记过。"
                )
            }
        }
        // 软提示：同商户 + 同金额 + 同时间窗，金额只作辅证绝不单独判重。
        guard let amount = current.amountMinor, amount > 0,
              let payee = current.payeeKey, !payee.isEmpty,
              let minute = current.minuteBucket else { return nil }
        for prior in history {
            guard prior.amountMinor == amount, prior.payeeKey == payee,
                  let priorMinute = prior.minuteBucket,
                  abs(minute - priorMinute) <= windowMinutes else { continue }
            return ScreenshotDuplicateCandidate(
                kind: .samePayeeAmountWindow, prior: prior,
                reason: "刚记过一笔相同商户、相同金额的账，请确认是不是重复截图。"
            )
        }
        return nil
    }
}
