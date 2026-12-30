import Foundation

struct ParsedReceipt {
    var amountMinor: Int64?
    var payee: String?
    /// 识别到的付款方式（银行/平台 + 卡类型 + 后四位）
    var payment: DetectedPaymentMethod?
    var confidence: Double
    var rawText: String
    /// 6 字段扩展：交易时间 / 字段级置信度（确认卡按字段高亮）
    var date: Date?
    var amountConfidence: Double = 0
    var payeeConfidence: Double = 0
    var dateConfidence: Double = 0
    /// 截图里能认出的备注 / 商品说明（选填，确认卡可改）
    var note: String? = nil
    /// 版面感知金额定位的告警（歧义 / 读不清 / 失败状态）；旧无几何输入时为空。
    var amountWarnings: [String] = []
    /// 交易状态词表分类（失败/关闭 → 提示勿入账；退款 → 保留并提示核对收支方向）。
    var transactionStatus: OCRTransactionStatus = .neutral
}

/// 从截图 OCR 文本里解析金额 / 商户 / 时间 / 付款方式。
/// 只做规则，不联网；识别不到就返回 nil，交给用户手填。
enum ScreenshotParser {
    /// 出现这些词的行，金额不可信（余额、优惠、额度、单号、时间等）——2026-12-24 审查 P0：
    /// 此前只按字高挑最大数字，订单号 / 日期 / 方法名会抢走主金额。
    private static let noiseKeywords = [
        "余额", "可用", "额度", "优惠", "红包", "积分", "立减", "抵扣",
        "手续费", "服务费", "已省", "原价", "抹零", "找零",
        "单号", "订单号", "流水号", "编号", "时间", "日期", "卡号", "尾号", "手机号", "有效期"
    ]

    /// 主金额通常和这些词同行；有它时抬高权重。
    private static let amountLabels = ["实付", "实际支付", "实际付款", "付款金额", "支付金额", "合计", "总价", "应付", "共付", "总计"]

    private static let payeeKeywords = ["收款方", "商户全称", "商户名称", "付款给", "转账给", "收款人", "商家"]

    private static let noteKeywords = ["备注", "商品说明", "交易说明", "转账备注", "付款备注", "摘要"]

    private static let successKeywords = ["付款成功", "支付成功", "转账成功", "交易成功", "已支付"]

    static func parse(lines: [OCRLine], now: Date = Date(), calendar: Calendar = AppCalendar.gregorian) -> ParsedReceipt {
        let texts = lines.map { $0.text }
        let rawText = texts.joined(separator: "\n")

        // 有 Vision 归一化几何时走三阶定位；旧夹具/纯文本行仍走原解析器作为回归 oracle。
        let hasGeometry = lines.filter { $0.w > 0 && $0.h > 0 }.count >= 2
        let resolution = hasGeometry ? OCRAmountLocator.resolve(lines: lines) : nil
        let amount: Int64?
        if let resolution, resolution.rejected {
            amount = nil
        } else {
            amount = resolution?.minor ?? extractAmount(lines: lines)
        }
        let payee = extractPayee(texts: texts)
        let payment = PaymentMethodDetector.detect(texts: texts)
        let status = OCRTransactionStatus.classify(rawText)
        let success = texts.contains(where: { line in successKeywords.contains(where: { line.contains($0) }) })
            || status == .success
        let date = extractDate(texts: texts, now: now, calendar: calendar)
        let note = extractNote(texts: texts, excludingPayee: payee)

        var warnings = resolution?.warnings ?? []
        switch status {
        case .failedOrClosed:
            warnings.append("截图显示交易已关闭或失败，请确认是否需要入账。")
        case .refund:
            warnings.append("截图显示已退款，请核对收支方向。")
        case .success, .neutral:
            break
        }

        var confidence = 0.0
        if amount != nil { confidence += 0.55 }
        if payee != nil { confidence += 0.2 }
        if payment != nil { confidence += 0.1 }
        if success { confidence += 0.2 }

        // 字段级置信度：截图一律要用户确认，但这几个分决定确认卡把焦点放哪儿。
        let amountConfidence: Double
        if amount == nil {
            amountConfidence = 0
        } else if let match = resolution?.candidates.first(where: { $0.minor == amount }) {
            let base = match.basis == "label" ? 0.96 : (match.certain ? 0.90 : 0.82)
            let penalty = warnings.contains(where: { $0.contains("接近的金额") }) ? 0.15 : 0
            amountConfidence = max(0, base - penalty)
        } else if success && payee != nil {
            amountConfidence = 0.95
        } else if success || payee != nil {
            amountConfidence = 0.88
        } else {
            amountConfidence = 0.72
        }
        let payeeConfidence: Double = payee == nil ? 0 : 0.9

        return ParsedReceipt(
            amountMinor: amount,
            payee: payee,
            payment: payment,
            confidence: min(1.0, confidence),
            rawText: rawText,
            date: date.date,
            amountConfidence: amountConfidence,
            payeeConfidence: payeeConfidence,
            dateConfidence: date.confidence,
            note: note,
            amountWarnings: warnings,
            transactionStatus: status
        )
    }

    // MARK: - 金额

    static func extractAmount(lines: [OCRLine]) -> Int64? {
        var candidates: [(minor: Int64, score: CGFloat)] = []

        for line in lines {
            let text = line.text
            if noiseKeywords.contains(where: { text.contains($0) }) { continue }
            // 纯长整数（≥6 位、无小数、无货币符号）更像订单号/流水号，不当金额候选
            let hasCurrency = text.contains("¥") || text.contains("￥") || text.contains("元")
            let hasDecimal = text.range(of: #"\d+[.,]\d{1,2}(?!\d)"#, options: .regularExpression) != nil
            if !hasCurrency && !hasDecimal && text.range(of: #"\d{6,}"#, options: .regularExpression) != nil { continue }
            guard let minor = firstAmount(in: text), minor > 0 else { continue }
            // 字越大越可能是主金额；货币符号 / 元 / 两位小数 / 「实付·合计」标签再加权
            var score = line.height
            if hasCurrency { score += 0.2 }
            if hasDecimal { score += 0.12 }
            if amountLabels.contains(where: { text.contains($0) }) { score += 0.3 }
            if successKeywords.contains(where: { text.contains($0) }) {
                score += 0.05
            }
            candidates.append((minor, score))
        }

        guard let best = candidates.max(by: { $0.score < $1.score }) else { return nil }
        return best.minor
    }

    /// 抓取一行里第一个像金额的数字
    static func firstAmount(in text: String) -> Int64? {
        let pattern = #"(?<![\d.])(\d{1,3}(?:,\d{3})+|\d+)(?:\.(\d{1,2}))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = regex.matches(in: text, range: range)
        guard let match = matches.first else { return nil }

        guard let wholeRange = Range(match.range(at: 1), in: text) else { return nil }
        let whole = text[wholeRange].replacingOccurrences(of: ",", with: "")

        var fraction = "00"
        if match.range(at: 2).location != NSNotFound, let fractionRange = Range(match.range(at: 2), in: text) {
            let digits = String(text[fractionRange])
            fraction = digits.count == 1 ? digits + "0" : digits
        }

        guard let yuan = Int64(whole), let cents = Int64(fraction) else { return nil }
        let (scaled, overflowA) = yuan.multipliedReportingOverflow(by: 100)
        let (total, overflowB) = scaled.addingReportingOverflow(cents)
        guard !overflowA, !overflowB else { return nil }
        return total
    }

    // MARK: - 商户

    static func extractPayee(texts: [String]) -> String? {
        for (index, text) in texts.enumerated() {
            for keyword in payeeKeywords where text.contains(keyword) {
                // 同一行「收款方：星巴克」
                if let separatorIndex = text.firstIndex(where: { $0 == ":" || $0 == "：" }) {
                    let value = String(text[text.index(after: separatorIndex)...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty { return clean(value) }
                }
                // 关键词单独一行，下一行是名字
                if index + 1 < texts.count {
                    let next = texts[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !next.isEmpty, !next.contains("¥"), !next.contains("元") {
                        return clean(next)
                    }
                }
            }
        }
        return nil
    }

    private static func clean(_ value: String) -> String {
        var text = value
        for suffix in ["有限公司", "有限责任公司", "科技", "商贸", "分公司"] {
            text = text.replacingOccurrences(of: suffix, with: "")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 备注

    /// 从截图里抽备注 / 商品说明：支持「备注：和同事午饭」与关键词单独一行、下一行是内容。
    static func extractNote(texts: [String], excludingPayee payee: String? = nil) -> String? {
        func cleanedNote(_ raw: String) -> String? {
            var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            value = value.trimmingCharacters(in: CharacterSet(charactersIn: "：:，,。.、-—_ "))
            guard !value.isEmpty, value.count >= 1 else { return nil }
            // 纯金额（例如「¥38.00」「38 元」）不能当备注；带文字的数值备注（「2人午餐」）保留。
            let amountChars = CharacterSet(charactersIn: "¥￥元, .，。")
            let stripped = value.unicodeScalars.filter { !amountChars.contains($0) }
            if !stripped.isEmpty, stripped.allSatisfy({ CharacterSet.decimalDigits.contains($0) }) { return nil }
            if successKeywords.contains(where: { value.contains($0) }) { return nil }
            if payeeKeywords.contains(where: { value.contains($0) }) { return nil }
            if let payee, !payee.isEmpty, value == payee || value.contains(payee) { return nil }
            return String(value.prefix(60))
        }

        for (index, text) in texts.enumerated() {
            for keyword in noteKeywords where text.contains(keyword) {
                if let separatorIndex = text.firstIndex(where: { $0 == ":" || $0 == "：" }) {
                    let value = String(text[text.index(after: separatorIndex)...])
                    if let note = cleanedNote(value) { return note }
                }
                if let keywordRange = text.range(of: keyword) {
                    let afterKeyword = String(text[keywordRange.upperBound...])
                    if let note = cleanedNote(afterKeyword) { return note }
                }
                if index + 1 < texts.count {
                    let next = texts[index + 1]
                    if let note = cleanedNote(next) { return note }
                }
            }
        }
        return nil
    }

    // MARK: - 时间

    /// 从截图行里抽交易时间：支持 2026-12-17 14:32、2026年12月17日、12月17日、今天 / 昨天。
    static func extractDate(
        texts: [String],
        now: Date = Date(),
        calendar: Calendar = AppCalendar.gregorian
    ) -> (date: Date?, confidence: Double) {
        let joined = texts.joined(separator: "\n")

        func makeDate(year: Int, month: Int, day: Int, hour: Int?, minute: Int?) -> Date? {
            var comps = DateComponents()
            comps.year = year
            comps.month = month
            comps.day = day
            comps.hour = hour ?? 12
            comps.minute = minute ?? 0
            guard let date = calendar.date(from: comps) else { return nil }
            let back = calendar.dateComponents([.year, .month, .day], from: date)
            guard back.year == year, back.month == month, back.day == day else { return nil }
            return date
        }

        if let regex = try? NSRegularExpression(pattern: #"(\d{4})\s*[-/年]\s*(\d{1,2})\s*[-/月]\s*(\d{1,2})(?:\s*[日号])?(?:\s+(\d{1,2}):(\d{2}))?"#) {
            let full = NSRange(joined.startIndex..<joined.endIndex, in: joined)
            if let m = regex.firstMatch(in: joined, range: full),
               let y = intGroup(m, 1, in: joined),
               let mo = intGroup(m, 2, in: joined),
               let d = intGroup(m, 3, in: joined) {
                let hour = intGroup(m, 4, in: joined)
                let minute = intGroup(m, 5, in: joined)
                if let date = makeDate(year: y, month: mo, day: d, hour: hour, minute: minute) {
                    return (date, 0.93)
                }
            }
        }

        if let regex = try? NSRegularExpression(pattern: #"(?<!\d)(\d{1,2})\s*月\s*(\d{1,2})(?:\s*[日号])?(?:\s+(\d{1,2}):(\d{2}))?"#) {
            let full = NSRange(joined.startIndex..<joined.endIndex, in: joined)
            if let m = regex.firstMatch(in: joined, range: full),
               let mo = intGroup(m, 1, in: joined),
               let d = intGroup(m, 2, in: joined) {
                let currentYear = calendar.component(.year, from: now)
                var year = currentYear
                if let candidate = makeDate(year: year, month: mo, day: d, hour: intGroup(m, 3, in: joined), minute: intGroup(m, 4, in: joined)),
                   candidate > now.addingTimeInterval(86400) {
                    year -= 1
                }
                if let date = makeDate(year: year, month: mo, day: d, hour: intGroup(m, 3, in: joined), minute: intGroup(m, 4, in: joined)) {
                    return (date, 0.88)
                }
            }
        }

        for (word, offset) in [("昨天", -1), ("昨日", -1), ("今天", 0), ("今日", 0)] where joined.contains(word) {
            if let base = calendar.date(byAdding: .day, value: offset, to: now) {
                return (base, 0.9)
            }
        }
        return (nil, 0)
    }

    private static func intGroup(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> Int? {
        guard index < match.numberOfRanges else { return nil }
        let nsRange = match.range(at: index)
        guard nsRange.location != NSNotFound, let range = Range(nsRange, in: text) else { return nil }
        return Int(text[range])
    }
}