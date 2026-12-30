import Foundation

/// 三阶金额定位结果（docs39 §2.1 / docs43 §4.1）：标签优先 → 视觉打分 → 硬拒识。
/// 纯 Swift，不依赖 Vision / UIKit，可在 CI 直接单测；旧 ScreenshotParser.extractAmount 保留为回归 oracle。
struct OCRAmountResolution {
    let minor: Int64?
    /// 命中的候选（按得分降序），用于证据展示与歧义解释。
    let candidates: [OCRAmountMatch]
    let warnings: [String]
    /// 强标签已出现但读不出金额：禁止视觉兜底猜一个数字。
    let rejected: Bool

    static let empty = OCRAmountResolution(minor: nil, candidates: [], warnings: [], rejected: false)
}

struct OCRAmountMatch: Equatable {
    let minor: Int64
    let score: Double
    let basis: String
    let lineID: Int
    let certain: Bool
}

enum OCRAmountLocator {
    /// 标签优先级：docs39「实付款 > 实付金额 > 实付」，随后是常见合计标签。
    static let prioritizedLabels = [
        "实付款", "实付金额", "实付", "实际支付", "实际付款", "付款金额", "支付金额",
        "合计", "总价", "应付", "共付", "总计"
    ]

    /// 余额 / 优惠 / 单号 / 日期等噪声行，金额不可信。
    static let excludeWords = [
        "余额", "可用", "额度", "优惠", "红包", "积分", "立减", "抵扣",
        "手续费", "服务费", "已省", "原价", "抹零", "找零",
        "单号", "订单号", "流水号", "编号", "时间", "日期", "卡号", "尾号", "手机号", "有效期"
    ]

    private static let minVisualScore = 2.2
    /// 与 Money 的 Int64 分上限对齐，超出即拒识，避免饱和成一个看似合法的大额。
    private static let maxSafeMinor: Int64 = Int64.max / 100

    /// 输入行必须带 Vision 归一化几何；否则返回 .empty，让调用方走旧解析器。
    static func resolve(lines: [OCRLine]) -> OCRAmountResolution {
        guard lines.contains(where: { $0.w > 0 && $0.h > 0 }) else { return .empty }
        let page = OCRPage(lines: lines).withoutChrome
        let ordered = page.topDown
        guard !ordered.isEmpty else {
            return OCRAmountResolution(minor: nil, candidates: [], warnings: ["这张图读不出文字，换一张截图或直接手动记一笔"], rejected: false)
        }

        let heights = ordered.map { $0.h }.sorted()
        let baseHeight = max(heights[heights.count / 2], 0.01)
        let maxHeight = heights.last ?? 0.04
        let minHeight = heights.first ?? 0.01
        let rowTolerance = OCRPage.rowTolerance(containsMoneyHint: true, maxHeight: maxHeight, minHeight: minHeight)
        let splitHint = splitBlocksWarning(lines: lines)

        // 阶段 1：标签优先（标签在左半屏，取同一视觉行右侧金额；同行多个取绝对值最大）。
        if let labeled = resolveByLabel(
            ordered: ordered,
            page: page,
            rowTolerance: rowTolerance,
            baseHeight: baseHeight
        ) {
            if let splitHint, !labeled.warnings.contains(splitHint) {
                return OCRAmountResolution(
                    minor: labeled.minor, candidates: labeled.candidates,
                    warnings: labeled.warnings + [splitHint], rejected: labeled.rejected
                )
            }
            return labeled
        }

        // 阶段 2：视觉打分 + 阶段 3：硬拒识 / 歧义提示。
        var candidates: [OCRAmountMatch] = []
        for line in ordered {
            guard !hasExcludeWord(line.text) else { continue }
            guard !isDateOrLongNumber(line.text) else { continue }
            let row = page.row(of: line, tolerance: rowTolerance)
            if row.contains(where: { hasExcludeWord($0.text) }) { continue }
            let amounts = amounts(in: line.text)
            guard let minor = amounts.max() else { continue }
            let score = visualScore(line: line, text: line.text, minor: minor, baseHeight: baseHeight, amounts: amounts)
            guard score >= minVisualScore else { continue }
            candidates.append(OCRAmountMatch(
                minor: minor,
                score: score,
                basis: "visual",
                lineID: line.lineID,
                certain: OCRMoneyNormalizer.isCertainWholeLine(line.text)
            ))
        }
        candidates.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.certain != $1.certain { return $0.certain }
            return $0.lineID < $1.lineID
        }

        guard let best = candidates.first else {
            return OCRAmountResolution(
                minor: nil,
                candidates: [],
                warnings: ["没找到足够可信的金额，请手动填写。"],
                rejected: true
            )
        }
        var warnings: [String] = []
        let runnerUp = candidates.dropFirst().first(where: { $0.minor != best.minor })
        if let runnerUp, best.score - runnerUp.score < 1.0 {
            warnings.append("发现两个接近的金额，请核对哪一项是实付。")
        }
        if let splitHint, !warnings.contains(splitHint) { warnings.append(splitHint) }
        return OCRAmountResolution(minor: best.minor, candidates: candidates, warnings: warnings, rejected: false)
    }

    // MARK: - 标签优先

    private static func resolveByLabel(
        ordered: [OCRLine],
        page: OCRPage,
        rowTolerance: Double,
        baseHeight: Double
    ) -> OCRAmountResolution? {
        for (priority, label) in prioritizedLabels.enumerated() {
            let labels = ordered.filter { line in
                guard line.text.contains(label) else { return false }
                if line.x > 0 && line.x >= 0.40 { return false }
                return !hasExcludeWord(line.text.replacingOccurrences(of: label, with: ""))
            }
            guard let labelLine = labels.first else { continue }
            let sameRow = page.row(of: labelLine, tolerance: rowTolerance)
                .filter { $0.lineID != labelLine.lineID && $0.x >= labelLine.maxX - 0.004 }
                .filter { !hasExcludeWord($0.text) }

            // 同一行所有右侧金额取绝对值最大（避免把小的优惠/余额数字当实付）。
            var bestValue: (minor: Int64, line: OCRLine)? = nil
            // Vision 常把「实付 ¥29.52」识别为同一条 OCRLine。
            if let labelRange = labelLine.text.range(of: label) {
                let afterLabel = String(labelLine.text[labelRange.upperBound...])
                if !hasExcludeWord(afterLabel), let inlineMinor = amounts(in: afterLabel).max(), inlineMinor > 0 {
                    bestValue = (inlineMinor, labelLine)
                }
            }
            for fragment in sameRow {
                for minor in amounts(in: fragment.text) where minor > 0 {
                    if bestValue == nil || minor > bestValue!.minor {
                        bestValue = (minor, fragment)
                    }
                }
            }

            // 标签单独一行时，向下找最近的一行「确定金额」（仅限紧邻 0.09 归一化距离）。
            if bestValue == nil, let labelIndex = ordered.firstIndex(where: { $0.lineID == labelLine.lineID }) {
                for next in ordered.dropFirst(labelIndex + 1).prefix(2) {
                    guard next.centerY >= labelLine.centerY - 0.09 else { break }
                    guard OCRMoneyNormalizer.isCertainWholeLine(next.text), !hasExcludeWord(next.text) else { continue }
                    if let minor = amounts(in: next.text).max(), minor > 0 {
                        bestValue = (minor, next)
                        break
                    }
                }
            }

            if let bestValue {
                let certain = OCRMoneyNormalizer.isCertainWholeLine(bestValue.line.text)
                let match = OCRAmountMatch(
                    minor: bestValue.minor,
                    score: 10.0 - Double(priority) * 0.1 + (certain ? 0.5 : 0),
                    basis: "label",
                    lineID: bestValue.line.lineID,
                    certain: certain
                )
                return OCRAmountResolution(minor: bestValue.minor, candidates: [match], warnings: [], rejected: false)
            }

            // 强「实付」标签出现却读不到金额：硬拒识，不让视觉打分猜一个订单号/余额。
            if priority <= 2 {
                return OCRAmountResolution(
                    minor: nil,
                    candidates: [],
                    warnings: ["找到了实付标签但金额读不清，请手动填写。"],
                    rejected: true
                )
            }
        }
        return nil
    }

    // MARK: - 视觉打分

    private static func visualScore(
        line: OCRLine,
        text: String,
        minor: Int64,
        baseHeight: Double,
        amounts: [Int64]
    ) -> Double {
        let ratio = line.h / baseHeight
        var score = 0.0
        if ratio >= 1.35 { score += 3.0 } else if ratio >= 1.18 { score += 0.8 }

        let token = canonicalAmountToken(for: minor, in: text)
        if token?.hasPrefix("-") == true || token?.hasPrefix("+") == true { score += 1.2 }
        if text.contains("¥") || text.contains("￥") || text.contains("元") || text.contains("块") || text.contains("RMB") || text.contains("Y") {
            score += 1.0
        }
        if residualCharacterCount(in: text, amounts: amounts) <= 1 { score += 1.2 }
        if line.centerY >= 0.30 && line.centerY <= 0.90 { } else { score -= 1.5 }
        if line.x < 0.32 { score -= 1.0 }
        if OCRMoneyNormalizer.isCertainWholeLine(text) { score += 0.8 }
        return score
    }

    /// 文本里出现的全部合法金额（正数、Int64 分安全范围），去重且按从小到大返回。
    static func amounts(in text: String) -> [Int64] {
        let scanned = scanMoneySurface(text)
        let pattern = #"(?<![\d.])[+\-]?[¥$]?\s*(\d{1,3}(?:,\d{3})+|\d+)(?:[.,](\d{1,2}))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(scanned.startIndex..<scanned.endIndex, in: scanned)
        var result: [Int64] = []
        for match in regex.matches(in: scanned, range: range) {
            guard let tokenRange = Range(match.range, in: scanned) else { continue }
            let token = String(scanned[tokenRange])
            guard let rawMinor = OCRMoneyNormalizer.minor(from: token),
                  rawMinor != 0, rawMinor != Int64.min,
                  abs(rawMinor) <= maxSafeMinor else { continue }
            // 方向由交易类型决定，版面定位只关心金额大小；"-¥18.00" 按 1800 分参与打分与歧义比较。
            let minor = abs(rawMinor)
            if !result.contains(minor) { result.append(minor) }
        }
        return result.sorted()
    }

    private static func canonicalAmountToken(for minor: Int64, in text: String) -> String? {
        for token in tokenCandidates(in: text) {
            if let parsed = OCRMoneyNormalizer.minor(from: token), parsed != Int64.min, abs(parsed) == minor {
                return token
            }
        }
        return nil
    }

    private static func tokenCandidates(in text: String) -> [String] {
        let scanned = scanMoneySurface(text)
        let pattern = #"(?<![\d.])[+\-]?[¥$]?\s*(\d{1,3}(?:,\d{3})+|\d+)(?:[.,](\d{1,2}))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: scanned, range: NSRange(scanned.startIndex..<scanned.endIndex, in: scanned))
            .compactMap { Range($0.range, in: scanned).map { String(scanned[$0]) } }
    }

    /// 噪声范围屏蔽（docs39 §2.1 noiseRanges）：日期时间、星号掩码、13+ 位单号、数量单位（150g / 2 件）。
    /// 返回归一化文本中要屏蔽的 Range，供金额扫描前替换为空格。
    static func noiseRanges(in normalizedText: String) -> [Range<String.Index>] {
        let patterns = [
            #"\d{4}\s*[-/年]\s*\d{1,2}\s*[-/月]\s*\d{1,2}(?:\s*[日号])?(?:\s+\d{1,2}:\d{2})?"#,
            #"\d{1,2}:\d{2}"#,
            #"\*{3,}"#,
            #"\d{13,}"#,
            #"\d+(?:\.\d+)?\s*(?:kg|ml|g|L|件|个|杯|份|瓶|包)"#
        ]
        var ranges: [Range<String.Index>] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let nsRange = NSRange(normalizedText.startIndex..<normalizedText.endIndex, in: normalizedText)
            for match in regex.matches(in: normalizedText, range: nsRange) {
                if let range = Range(match.range, in: normalizedText) { ranges.append(range) }
            }
        }
        return ranges
    }

    /// 归一化 + 噪声范围屏蔽，保证日期/单号/数量不会被当成金额候选。
    private static func scanMoneySurface(_ raw: String) -> String {
        let text = scanNormalized(raw)
        var masked = text
        for range in noiseRanges(in: text).sorted(by: { $0.lowerBound > $1.lowerBound }) {
            masked.replaceSubrange(range, with: String(repeating: " ", count: text.distance(from: range.lowerBound, to: range.upperBound)))
        }
        return masked
    }

    /// 多笔小票 / 拆单提示（docs39 §2.1 splitBlocks）：同一截图出现 ≥2 个「实付/合计」金额块时只提示、不自动合并。
    static func splitBlocksWarning(lines: [OCRLine]) -> String? {
        let rows = OCRPage(lines: lines).withoutChrome.clusteredRows(tolerance: 0.016)
        var strongAmounts: Set<Int64> = []
        for row in rows {
            let joined = row.map(\.text).joined(separator: " ")
            guard prioritizedLabels.contains(where: { joined.contains($0) }) else { continue }
            for value in amounts(in: joined) where value > 0 { strongAmounts.insert(value) }
        }
        return strongAmounts.count >= 2 ? "截图里有多笔金额，已按最上面一笔解析，请核对。" : nil
    }

    /// 去掉金额 token 与常见货币/标点/空白后剩余的正文字符数（用于「残字 ≤1」打分）。
    private static func residualCharacterCount(in text: String, amounts: [Int64]) -> Int {
        var rest = scanMoneySurface(text)
        for token in tokenCandidates(in: text) {
            rest = rest.replacingOccurrences(of: token, with: "")
        }
        let ignorable = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "¥$元块.,+-()（）:："))
        return rest.unicodeScalars.filter { !ignorable.contains($0) }.count
    }

    private static func scanNormalized(_ raw: String) -> String {
        var mapped = ""
        for ch in raw {
            switch ch {
            case "０": mapped.append("0")
            case "１": mapped.append("1")
            case "２": mapped.append("2")
            case "３": mapped.append("3")
            case "４": mapped.append("4")
            case "５": mapped.append("5")
            case "６": mapped.append("6")
            case "７": mapped.append("7")
            case "８": mapped.append("8")
            case "９": mapped.append("9")
            case "．": mapped.append(".")
            case "，": mapped.append(",")
            case "＋": mapped.append("+")
            case "－", "−", "–", "—": mapped.append("-")
            case "￥": mapped.append("¥")
            case "·": mapped.append(".")
            case "①", "②", "③", "④", "⑤", "⑥", "⑦", "⑧", "⑨", "⑩", "○", "?": mapped.append(" ")
            default: mapped.append(ch)
            }
        }
        return mapped
    }

    private static func hasExcludeWord(_ text: String) -> Bool {
        excludeWords.contains(where: { text.contains($0) })
    }

    private static func isDateOrLongNumber(_ text: String) -> Bool {
        if text.range(of: #"\d{4}\s*[-/年]\s*\d{1,2}\s*[-/月]\s*\d{1,2}"#, options: .regularExpression) != nil { return true }
        if text.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression) != nil { return true }
        let hasCurrency = text.contains("¥") || text.contains("￥") || text.contains("元") || text.contains("块")
        let hasDecimal = text.range(of: #"\d+[.,]\d{1,2}(?!\d)"#, options: .regularExpression) != nil
        return !hasCurrency && !hasDecimal && text.range(of: #"\d{6,}"#, options: .regularExpression) != nil
    }
}
