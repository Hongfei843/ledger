import Foundation

/// 证据化字段置信度与金额原文白名单（docs39 §2.4 / docs43 §4.1 R5 第一层）。
/// 纯值类型/纯函数：无证据时 score=nil，绝不伪造 0.8；金额必须命中原文印出的数字。
enum FieldEvidenceOrigin: String, Equatable {
    case visionOCR
    case speechTranscript
    case rawText
    case rule
    case memory
    case modelProposal
    case userEdited
}

struct FieldEvidence: Equatable {
    let origin: FieldEvidenceOrigin
    let rawText: String?
    let ocrConfidence: Double?
    let lineID: Int?
    /// 归一化坐标（Vision 原点左下，0…1），仅截图 OCR 证据有值。
    let x: Double?
    let y: Double?
    let w: Double?
    let h: Double?
    let ruleID: String?

    init(
        origin: FieldEvidenceOrigin,
        rawText: String? = nil,
        ocrConfidence: Double? = nil,
        lineID: Int? = nil,
        x: Double? = nil,
        y: Double? = nil,
        w: Double? = nil,
        h: Double? = nil,
        ruleID: String? = nil
    ) {
        self.origin = origin
        self.rawText = rawText
        self.ocrConfidence = ocrConfidence
        self.lineID = lineID
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.ruleID = ruleID
    }

    static func from(_ line: OCRLine) -> FieldEvidence {
        FieldEvidence(
            origin: .visionOCR,
            rawText: line.text,
            ocrConfidence: line.confidence > 0 ? line.confidence : nil,
            lineID: line.lineID,
            x: line.x > 0 || line.w > 0 ? line.x : nil,
            y: line.y > 0 || line.h > 0 ? line.y : nil,
            w: line.w > 0 ? line.w : nil,
            h: line.h > 0 ? line.h : nil
        )
    }
}

enum EvidenceBasis: Equatable {
    case ocrLines
    case printedNumberMatch
    case ruleMatch
    case memory(agreed: Int, of: Int)
    case modelProposal
    case userEdited
    case none
}

struct EvidenceConfidence: Equatable {
    /// 无证据时必须是 nil，不允许伪造数值。
    let score: Double?
    let level: FieldConfidenceLevel
    let basis: EvidenceBasis
    let evidence: [FieldEvidence]
    let explanation: String?

    static let none = EvidenceConfidence(
        score: nil, level: .low, basis: .none, evidence: [], explanation: "没有可核实的依据"
    )

    static func level(for score: Double?) -> FieldConfidenceLevel {
        guard let score else { return .low }
        if score >= 0.9 { return .high }
        if score >= 0.6 { return .medium }
        return .low
    }
}

/// 金额原文数字白名单：amountMinor 必须在原文中真的印出（允许全角/逗号/小数点/货币符号归一），
/// 编造、加总、四舍五入出来的数字一律不通过。
enum AmountPrintWhitelist {
    /// 只匹配完整金额 token，避免 "1234" 命中 "12345" 的子串。
    static func contains(amountMinor: Int64, in rawText: String) -> Bool {
        guard amountMinor > 0 else { return false }
        let expected = canonicalDigits(Money.rawText(amountMinor))
        let normalized = normalizedText(rawText)
        let pattern = #"(?<![\d])([+\-]?[¥$]?\s*)(\d[\d.,·]*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        for match in regex.matches(in: normalized, range: range) {
            guard let tokenRange = Range(match.range(at: 2), in: normalized) else { continue }
            let token = String(normalized[tokenRange])
            guard let minor = OCRMoneyNormalizer.minor(from: token), minor == amountMinor else { continue }
            // 规范小数位后与原文数字严格一致；允许无小数的整数元（29 → 29.00）与末尾多一位 OCR 零（29.520）。
            let digits = canonicalDigits(token)
            if digits == expected || digits + ".00" == expected || digits == expected + "0" {
                return true
            }
        }
        return false
    }

    private static func canonicalDigits(_ text: String) -> String {
        let normalized = normalizedText(text)
        return normalized.filter { $0.isNumber || $0 == "." }
    }

    private static func normalizedText(_ text: String) -> String {
        var out = ""
        for ch in text {
            switch ch {
            case "０": out.append("0")
            case "１": out.append("1")
            case "２": out.append("2")
            case "３": out.append("3")
            case "４": out.append("4")
            case "５": out.append("5")
            case "６": out.append("6")
            case "７": out.append("7")
            case "８": out.append("8")
            case "９": out.append("9")
            case "．", "·": out.append(".")
            case "，": out.append(",")
            case "－", "−", "–", "—": out.append("-")
            case "￥": out.append("¥")
            default: out.append(ch)
            }
        }
        return out
    }
}

enum EvidenceConfidenceCalculator {
    /// 金额置信度 = 命中白名单的证据里最低 Vision OCR 置信度；任一条不满足白名单则降级 .low + nil。
    static func amount(
        amountMinor: Int64?,
        rawText: String,
        evidences: [FieldEvidence]
    ) -> EvidenceConfidence {
        guard let amountMinor, amountMinor > 0 else { return .none }
        guard !evidences.isEmpty else {
            return EvidenceConfidence(
                score: nil, level: .low, basis: .none, evidence: [],
                explanation: "没有金额依据"
            )
        }
        let matched = evidences.filter { evidence in
            guard let text = evidence.rawText else { return false }
            return AmountPrintWhitelist.contains(amountMinor: amountMinor, in: text)
        }
        guard !matched.isEmpty else {
            return EvidenceConfidence(
                score: nil, level: .low, basis: .none, evidence: [],
                explanation: "金额未命中原文印出的数字"
            )
        }
        let scores = matched.compactMap(\.ocrConfidence)
        let score = scores.isEmpty ? nil : scores.min()
        return EvidenceConfidence(
            score: score,
            level: EvidenceConfidence.level(for: score),
            basis: .printedNumberMatch,
            evidence: matched,
            explanation: score == nil ? "命中原文数字，但缺少 OCR 置信度" : "金额与原文数字一致（最低 OCR \(Int(score! * 100))%）"
        )
    }
}
