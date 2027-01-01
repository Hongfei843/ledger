import Foundation

/// 口语/中文金额匹配结果。
///
/// 注意：`range` 是 UTF-16 `NSRange`，对应 `SpokenAmountParser.normalize(输入原文)` 中的位置，
/// 不是未经 normalize 的原始字符串位置（全角转半角、空白折叠可能改变下标）。
/// 下游若要扣除已识别金额片段，请对 `normalize(text)` 用 `Range(match.range, in: normalized)` 转换。
struct SpokenAmountMatch: Equatable {
    /// 解析出的金额（单位：分），恒为非负。
    let minor: Int64
    /// 在 `SpokenAmountParser.normalize(原文)` 中的 UTF-16 范围。
    let range: NSRange
    /// 匹配到的短语原文（取自 normalized 文本）。
    let matchedText: String
    /// 置信度，0...1（仅用于排序/展示，不参与金额运算）。
    let confidence: Double
}

/// 全仓统一的中文/口语金额纯函数解析器。
///
/// - 只依赖 Foundation；不 import SwiftData / SwiftUI / Speech；不读库、不联网。
/// - 所有金额都是 `Int64` 分、非负；金额运算只用 `Int64` 溢出检查或 `Decimal`，绝不用 `Double`。
/// - 口语尾零省略统一规则：无显式单位的尾数字 `d` 跟在前一个显式单位 `U`（十/百/千/万/亿）后，
///   若中间没有「零」显式补零，则尾值 = `d * (U / 10)`；遇到「零」则重置隐式缩放、按面值补零。
///   验证：`三千二` = 3000 + 2*(1000/10) = 3200；`三十二` = 30 + 2*(10/10) = 32；
///   `一万二` = 10000 + 2*(10000/10) = 12000；`三百五` = 300 + 5*(100/10) = 350；
///   `一百零五`（有零）= 100 + 5 = 105；`十万零五`（有零）= 100000 + 5 = 100005。
enum SpokenAmountParser {
    // MARK: - 字符表

    private static let chineseDigits: [Character: Int64] = [
        "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
        "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
    ]

    private static let smallUnits: [Character: Int64] = [
        "十": 10, "百": 100, "千": 1000
    ]

    private static let asciiFromChineseDigit: [Character: Character] = [
        "零": "0", "〇": "0", "一": "1", "二": "2", "两": "2", "三": "3", "四": "4",
        "五": "5", "六": "6", "七": "7", "八": "8", "九": "9"
    ]

    private static let fullwidthMap: [Character: Character] = [
        "０": "0", "１": "1", "２": "2", "３": "3", "４": "4",
        "５": "5", "６": "6", "７": "7", "８": "8", "９": "9",
        "．": ".", "：": ":", "；": ";", "（": "(",
        "）": ")", "－": "-", "＋": "+", "￥": "¥", "　": " ", "％": "%"
    ]

    // MARK: - 归一化

    /// 全角数字/常用标点转半角（保留中文逗号 `，` 与句号 `。`，避免把句子停顿误当千分位）、
    /// 换行/制表符转单个空格、折叠连续空格并去掉首尾空白。幂等。
    static func normalize(_ text: String) -> String {
        let mappedChars = text.map { fullwidthMap[$0] ?? $0 }
        var result = String(mappedChars)
        for newline in ["\r\n", "\n", "\r", "\t"] {
            result = result.replacingOccurrences(of: newline, with: " ")
        }
        while result.contains("  ") {
            result = result.replacingOccurrences(of: "  ", with: " ")
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 中文整数

    /// 中文数字 → 整数（支持 零〇一二两三四五六七八九十百千万亿 与口语省略尾零）。
    /// 空串、非中文数字字符、连续裸数字（如「二三」）、`Int64` 溢出均返回 nil。
    static func parseChineseInteger(_ raw: String) -> Int64? {
        let text = raw.filter { !$0.isWhitespace }
        guard !text.isEmpty else { return nil }

        var total: Int64 = 0
        var section: Int64 = 0
        var number: Int64? = nil
        var lastUnit: Int64 = 0
        var afterZero = false
        var sawAny = false

        for ch in text {
            if ch == "零" || ch == "〇" {
                // 显式补零：重置隐式尾数缩放（如 一百零五 = 105，而非 150）。
                // 「零」前若悬着一个裸数字（如「一零」）不属于合法读法，拒绝。
                if number != nil { return nil }
                afterZero = true
                sawAny = true
                continue
            }
            if let digit = chineseDigits[ch] {
                if number != nil { return nil }
                number = digit
                sawAny = true
                continue
            }
            if let unit = smallUnits[ch] {
                let n = number ?? 1
                let (prod, o1) = n.multipliedReportingOverflow(by: unit)
                guard !o1 else { return nil }
                let (s, o2) = section.addingReportingOverflow(prod)
                guard !o2 else { return nil }
                section = s
                number = nil
                lastUnit = unit
                afterZero = false
                sawAny = true
                continue
            }
            if ch == "万" {
                let (secSum, o1) = section.addingReportingOverflow(number ?? 0)
                guard !o1 else { return nil }
                var base = secSum
                if base == 0 && total == 0 && !afterZero {
                    base = 1 // 裸「万」按一万理解
                }
                let (scaled, o2) = base.multipliedReportingOverflow(by: 10000)
                guard !o2 else { return nil }
                let (t, o3) = total.addingReportingOverflow(scaled)
                guard !o3 else { return nil }
                total = t
                section = 0
                number = nil
                lastUnit = 10000
                afterZero = false
                sawAny = true
                continue
            }
            if ch == "亿" {
                let (a, o1) = total.addingReportingOverflow(section)
                guard !o1 else { return nil }
                let (b, o2) = a.addingReportingOverflow(number ?? 0)
                guard !o2 else { return nil }
                let base: Int64 = b != 0 ? b : (afterZero ? 0 : 1)
                let (scaled, o3) = base.multipliedReportingOverflow(by: 100_000_000)
                guard !o3 else { return nil }
                total = scaled
                section = 0
                number = nil
                lastUnit = 100_000_000
                afterZero = false
                sawAny = true
                continue
            }
            return nil
        }

        guard sawAny else { return nil }

        var tail = section
        if let n = number {
            let inc: Int64
            if afterZero || lastUnit <= 0 {
                inc = n
            } else {
                let (scaled, o) = n.multipliedReportingOverflow(by: lastUnit / 10)
                guard !o else { return nil }
                inc = scaled
            }
            let (t, o) = tail.addingReportingOverflow(inc)
            guard !o else { return nil }
            tail = t
        }
        let (finalValue, finalOverflow) = total.addingReportingOverflow(tail)
        return finalOverflow ? nil : finalValue
    }

    // MARK: - 单短语金额 → 分

    /// 解析单个金额短语（分），结果恒为非负 `Int64` 或 nil。
    /// 支持：`32`、`32.5`、`32.50`、`1,234.56`、`¥88.5`、`三十五`、`三百块五毛`、`三块五`、
    /// `15块5`、`32块5分`、`32块05`、`32块零5`、`八毛`、`五毛五`、`五角五分`、`两块五毛八` 等。
    static func amountMinor(fromPhrase phrase: String) -> Int64? {
        var s = normalize(phrase).replacingOccurrences(of: "，", with: ",")
        s = String(s.filter { !$0.isWhitespace })
        guard !s.isEmpty, !s.contains("-"), !s.contains("+") else { return nil }
        if s.hasPrefix("¥") {
            s.removeFirst()
        }
        guard !s.isEmpty, !s.contains("¥") else { return nil }

        let hasYuan = s.range(of: #"块钱|块|元|圆"#, options: .regularExpression) != nil
        if !hasYuan {
            // 1) 纯毛/角短语：八毛 = 80，五毛五 = 55，五角五分 = 55
            if let jm = firstMatch(#"^([零〇一二两三四五六七八九十百\d]{1,6})[毛角]([\s\S]*)$"#, in: s),
               let jiaoToken = group(jm, 1, in: s) {
                guard let j = parseSmallNumberToken(jiaoToken), (0..<100).contains(j) else { return nil }
                let rest = group(jm, 2, in: s) ?? ""
                var f: Int64 = 0
                if !rest.isEmpty {
                    let fToken = rest.hasSuffix("分") ? String(rest.dropLast()) : rest
                    guard let parsedF = parseSmallNumberToken(fToken), (0..<100).contains(parsedF) else { return nil }
                    f = parsedF
                }
                return j * 10 + f
            }
            if s.contains("毛") || s.contains("角") {
                return nil
            }

            // 2) 纯分短语：五分 = 5，十二分 = 12
            if let fm = firstMatch(#"^([零〇一二两三四五六七八九十\d]{1,6})分$"#, in: s),
               let fToken = group(fm, 1, in: s) {
                guard let f = parseSmallNumberToken(fToken), (0..<100).contains(f) else { return nil }
                return f
            }
            if s.contains("分") {
                return nil
            }

            // 3) 阿拉伯整数 / 小数（可带千分位逗号）
            if s.rangeOfCharacter(from: .decimalDigits) != nil {
                return arabicDecimalMinor(s)
            }

            // 4) 纯中文数字按「元」折算成分
            guard let yuan = parseChineseInteger(s), yuan >= 0 else { return nil }
            let (minor, overflow) = yuan.multipliedReportingOverflow(by: 100)
            return overflow ? nil : minor
        }

        // 含块/元/圆：拆出整数（或小数）主部 + 零/毛/分尾
        guard let unitRange = s.range(of: #"块钱|块|元|圆"#, options: .regularExpression) else { return nil }
        let head = String(s[..<unitRange.lowerBound])
        let rest = String(s[unitRange.upperBound...])
        guard !head.isEmpty else { return nil }

        if head.contains(".") {
            guard rest.isEmpty else { return nil }
            return arabicDecimalMinor(head)
        }

        let yuan: Int64?
        if head.range(of: #"^(?:\d{1,3}(?:,\d{3})+|\d+)$"#, options: .regularExpression) != nil {
            yuan = Int64(head.replacingOccurrences(of: ",", with: ""))
        } else {
            yuan = parseChineseInteger(head)
        }
        guard let yuanValue = yuan, yuanValue >= 0 else { return nil }
        let (baseMinor, baseOverflow) = yuanValue.multipliedReportingOverflow(by: 100)
        guard !baseOverflow else { return nil }
        if rest.isEmpty { return baseMinor }

        // 零后一位（或 0X）在块后表示分：30块零5 = 30块零5分 = 3005 分
        if rest.hasPrefix("零") {
            var afterZ = String(rest.dropFirst())
            if afterZ.hasSuffix("分") { afterZ = String(afterZ.dropLast()) }
            guard let f = parseSmallNumberToken(afterZ), (0..<100).contains(f) else { return nil }
            let (sum, overflow) = baseMinor.addingReportingOverflow(f)
            return overflow ? nil : sum
        }

        // 毛/角 + 可选分
        if let jmRange = rest.range(of: #"[毛角]"#, options: .regularExpression) {
            let jiaoToken = String(rest[..<jmRange.lowerBound])
            var fenPart = String(rest[jmRange.upperBound...])
            guard let j = parseSmallNumberToken(jiaoToken), (0..<100).contains(j) else { return nil }
            var f: Int64 = 0
            if !fenPart.isEmpty {
                if fenPart.hasSuffix("分") { fenPart = String(fenPart.dropLast()) }
                guard let parsedF = parseSmallNumberToken(fenPart), (0..<100).contains(parsedF) else { return nil }
                f = parsedF
            }
            let (tail, o1) = (j * 10).addingReportingOverflow(f)
            guard !o1 else { return nil }
            let (sum, o2) = baseMinor.addingReportingOverflow(tail)
            return o2 ? nil : sum
        }

        // 显式「分」结尾：32块5分 = 3205，32块05分 = 3205
        if rest.hasSuffix("分") {
            let fToken = String(rest.dropLast())
            guard let f = parseSmallNumberToken(fToken), (0..<100).contains(f) else { return nil }
            let (sum, overflow) = baseMinor.addingReportingOverflow(f)
            return overflow ? nil : sum
        }

        // 块后无单位裸尾：1 位当角（三块五=350），2 位按角分（32块05=3205）
        guard let ascii = chineseDigitsToAscii(rest) else { return nil }
        if ascii.count == 1, let d = Int64(ascii) {
            let (sum, overflow) = baseMinor.addingReportingOverflow(d * 10)
            return overflow ? nil : sum
        }
        if ascii.count == 2, let cents = Int64(ascii) {
            let (sum, overflow) = baseMinor.addingReportingOverflow(cents)
            return overflow ? nil : sum
        }
        return nil
    }

    // MARK: - 文本扫描

    /// 文本中按出现顺序的第一个金额（跳过尾号、日期、人数、期数等非金额上下文）。
    static func firstAmount(in text: String) -> SpokenAmountMatch? {
        allAmounts(in: text).first
    }

    /// 文本中所有非重叠金额，按出现位置（normalized 文本中的 `range.location`）升序返回。
    /// 已匹配长短语（如 `三百块五毛`）后，不再重复返回其子片段（`三百`、`五毛`）。
    static func allAmounts(in text: String) -> [SpokenAmountMatch] {
        let normalized = normalize(text)
        return allAmounts(inNormalized: normalized)
    }

    /// 在已完成 `normalize` 的文本中扫描金额（内部供切句/账户/流水内核复用，避免重复归一化）。
    static func allAmounts(inNormalized text: String) -> [SpokenAmountMatch] {
        guard !text.isEmpty else { return [] }
        var results: [SpokenAmountMatch] = []
        var claimed: [NSRange] = []

        func overlapsClaimed(_ r: NSRange) -> Bool {
            for c in claimed where rangesOverlap(r, c) { return true }
            return false
        }

        func appendClaim(range: NSRange, phrase: String, minor: Int64, confidence: Double) {
            guard range.location != NSNotFound, range.length > 0,
                  let stringRange = Range(range, in: text) else { return }
            let exactText = String(text[stringRange])
            claimed.append(range)
            results.append(SpokenAmountMatch(
                minor: minor,
                range: range,
                matchedText: exactText.isEmpty ? phrase : exactText,
                confidence: min(1.0, max(0.0, confidence))
            ))
        }

        // 1) ¥ 前缀
        for m in matches(Self.regexP1, in: text) {
            guard !overlapsClaimed(m.range),
                  let raw = substring(of: m.range, in: text),
                  let minor = amountMinor(fromPhrase: raw) else { continue }
            appendClaim(range: m.range, phrase: raw, minor: minor, confidence: 1.0)
        }

        // 2) 数字/中文数字 + 块/元/圆（含角分尾；用 backtrack 去掉偶发多带的尾字）
        for m in matches(Self.regexP2, in: text) {
            guard !overlapsClaimed(m.range),
                  let raw = substring(of: m.range, in: text) else { continue }
            if let (phrase, minor) = backtrackedAmount(from: raw) {
                let r = NSRange(location: m.range.location, length: phrase.utf16.count)
                if !overlapsClaimed(r) {
                    appendClaim(range: r, phrase: phrase, minor: minor, confidence: 0.98)
                }
            }
        }

        // 3a) 独立 毛/角 短语
        for m in matches(Self.regexP3Jiao, in: text) {
            guard !overlapsClaimed(m.range),
                  let raw = substring(of: m.range, in: text),
                  let (phrase, minor) = backtrackedAmount(from: raw),
                  minor > 0 else { continue }
            let r = NSRange(location: m.range.location, length: phrase.utf16.count)
            if !overlapsClaimed(r) {
                appendClaim(range: r, phrase: phrase, minor: minor, confidence: 0.92)
            }
        }

        // 3b) 独立 N分（必须带明确数字字符，且后面不是「之」，排除 十分感谢 / 三分之一）
        for m in matches(Self.regexP3Fen, in: text) {
            guard !overlapsClaimed(m.range),
                  let raw = substring(of: m.range, in: text) else { continue }
            let body = raw.hasSuffix("分") ? String(raw.dropLast()).trimmingCharacters(in: .whitespaces) : raw
            let hasExplicitDigit = body.contains(where: { ($0 >= "0" && $0 <= "9") || (chineseDigits[$0] != nil && $0 != "零" && $0 != "〇") })
            guard hasExplicitDigit, let minor = amountMinor(fromPhrase: raw) else { continue }
            appendClaim(range: m.range, phrase: raw, minor: minor, confidence: 0.85)
        }

        // 4) 无单位小数 / 千分位数字（32.5、1,234.56）
        for m in matches(Self.regexP4, in: text) {
            guard !overlapsClaimed(m.range),
                  let phrase = substring(of: m.range, in: text),
                  let minor = amountMinor(fromPhrase: phrase), minor != 0 else { continue }
            let ctx = contextWindow(around: m.range, in: text, before: 12, after: 4)
            if ctx.before.range(of: #"(?:版本|version|v|V)\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                continue
            }
            appendClaim(range: m.range, phrase: phrase, minor: minor, confidence: 0.92)
        }

        // 5) 无单位阿拉伯整数：严格排除尾号/卡号/日期/时间/期数/人数/件数/长串号码
        for m in matches(Self.regexP5, in: text) {
            guard !overlapsClaimed(m.range),
                  let digits = substring(of: m.range, in: text) else { continue }
            if isExcludedArabicContext(around: m.range, digitCount: digits.count, in: text) { continue }
            guard let minor = amountMinor(fromPhrase: digits), minor > 0 else { continue }
            let ctx = contextWindow(around: m.range, in: text, before: 12, after: 6)
            let hasMoneyContext = containsMoneyContext(before: ctx.before, after: ctx.after)
            appendClaim(range: m.range, phrase: digits, minor: minor, confidence: hasMoneyContext ? 0.9 : 0.75)
        }

        // 6) 无货币后缀的中文数字串（≥2 字，如「三万二」「三千二」「一万二」）
        for m in matches(Self.regexP6, in: text) {
            guard !overlapsClaimed(m.range),
                  let part = substring(of: m.range, in: text) else { continue }
            guard part.contains(where: { chineseDigits[$0] != nil || $0 == "十" }) else { continue }
            if part == "万一" || part == "千万" { continue }
            let prevChar = character(before: m.range.location, in: text)
            let nextChar = character(atUTF16Offset: m.range.location + m.range.length, in: text)
            if let prev = prevChar, "第周期拜星月年".contains(prev) { continue }
            if let next = nextChar, "个人天号日月年点期杯次件岁折之别倍楼层斤成毛角分元块圆".contains(next) { continue }
            guard let minor = amountMinor(fromPhrase: part), minor > 0 else { continue }
            let ctx = contextWindow(around: m.range, in: text, before: 12, after: 6)
            let conf = (containsMoneyContext(before: ctx.before, after: ctx.after) || text == part) ? 0.88 : 0.6
            appendClaim(range: m.range, phrase: part, minor: minor, confidence: conf)
        }

        results.sort { lhs, rhs in
            lhs.range.location != rhs.range.location
                ? lhs.range.location < rhs.range.location
                : lhs.range.length > rhs.range.length
        }
        // 兜底去重（防御性，正常 claimed 已保证互不重叠）
        var deduped: [SpokenAmountMatch] = []
        for item in results {
            if deduped.last.map({ rangesOverlap($0.range, item.range) }) ?? false { continue }
            deduped.append(item)
        }
        return deduped
    }

    /// 改口优先的金额短语原文（如「32」「三十二块五」）：处理「不对是」「改成/改为」「不是X是Y」「说错了」，
    /// 多个改口标记并存时按在文中出现的位置取**最后一次**改口；直接可作为 `amountMinor(fromPhrase:)` 输入。
    /// 无金额可识别时返回空串 `""`。
    static func preferredAmountText(in text: String) -> String {
        let normalized = normalize(text)
        let explicitMarkers = ["不对，是", "不对,是", "不对是", "说错了", "应该是", "改成", "改为", "不对"]
        var bestExplicit: (position: Int, upper: String.Index)? = nil
        for marker in explicitMarkers {
            if let r = normalized.range(of: marker, options: .backwards) {
                let pos = normalized.distance(from: normalized.startIndex, to: r.lowerBound)
                if bestExplicit == nil || pos > bestExplicit!.position {
                    bestExplicit = (pos, r.upperBound)
                }
            }
        }
        let notMarkerRange = normalized.range(of: "不是", options: .backwards)
        let notPos = notMarkerRange.map { normalized.distance(from: normalized.startIndex, to: $0.lowerBound) }

        if let explicit = bestExplicit, notPos == nil || explicit.position >= (notPos ?? -1) {
            var tail = String(normalized[explicit.upper...]).trimmingCharacters(in: .whitespacesAndNewlines)
            tail = stripLeadingSeparators(tail)
            if tail.hasPrefix("是") {
                tail = String(tail.dropFirst())
                tail = stripLeadingSeparators(tail)
            }
            if let match = allAmounts(inNormalized: normalize(tail)).first {
                return match.matchedText
            }
            if let lastInOriginal = allAmounts(inNormalized: normalized).last {
                return lastInOriginal.matchedText
            }
            return ""
        }

        if let nr = notMarkerRange {
            let head = String(normalized[..<nr.lowerBound])
            let tail = String(normalized[nr.upperBound...])
            if let shi = tail.range(of: "是") {
                let after = String(tail[shi.upperBound...])
                if let m = allAmounts(inNormalized: normalize(after)).first {
                    return m.matchedText
                }
            }
            if let m = allAmounts(inNormalized: normalize(head)).last {
                return m.matchedText
            }
            if let m = allAmounts(inNormalized: normalize(tail)).first {
                return m.matchedText
            }
        }

        return bestAmountMatch(in: normalized)?.matchedText ?? ""
    }

    /// 面向记账单句的「最优金额」：在 `allAmounts` 基础上考虑实付/花了等正向词与原价/优惠/额度等负向词。
    /// 与 `firstAmount`（纯位置第一个）区分，供记账内核在「原价99优惠10实付89」这类句子里选 89。
    static func bestAmountMatch(in text: String) -> SpokenAmountMatch? {
        let normalized = normalize(text)
        let candidates = allAmounts(inNormalized: normalized)
        guard !candidates.isEmpty else { return nil }

        let positiveWords = [
            "实付", "实际", "合计", "一共", "总共", "共花", "花了", "付了", "付款", "支付",
            "消费", "用了", "充值", "交了", "买", "吃", "喝", "转了", "转给", "给了", "还了", "到手"
        ]
        let negativeWords = [
            "原价", "优惠", "立减", "满减", "折扣", "打折", "便宜", "省了", "节省", "券",
            "抵扣", "可用", "返现", "积分"
        ]

        var best: SpokenAmountMatch? = nil
        var bestScore = -Double.greatestFiniteMagnitude
        for candidate in candidates {
            let ctx = contextWindow(around: candidate.range, in: normalized, before: 14, after: 8)
            var score = candidate.confidence * 10
            if positiveWords.contains(where: { ctx.before.contains($0) }) { score += 3.0 }
            // 负向词只看紧邻金额前的 4 个字，避免「原价99优惠10实付89」里的「实付89」被前面的「优惠」误伤。
            let beforeNear = String(ctx.before.suffix(4))
            if negativeWords.contains(where: { beforeNear.contains($0) }) {
                score -= 5.0
            }
            if ctx.before.range(of: #"(?:信用)?额度\s*$"#, options: .regularExpression) != nil,
               !ctx.before.hasSuffix("已用额度") {
                score -= 5.0
            }
            if ctx.before.range(of: #"余额\s*$"#, options: .regularExpression) != nil {
                score -= 2.0
            }
            if score > bestScore {
                bestScore = score
                best = candidate
            }
        }
        return best ?? candidates.first
    }

    // MARK: - Private helpers

    private static let regexP1: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"[¥]\s*(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?"#
    )

    private static let regexP2: NSRegularExpression? = {
        let head = #"(?:\d{1,3}(?:,\d{3})+(?:\.\d{1,2})?|\d+(?:\.\d{1,2})?|[零〇一二两三四五六七八九十百千万亿]+)"#
        let tail = #"(?:\s*零\s*[零〇一二两三四五六七八九十\d]{1,4}\s*分?|\s*[零〇一二两三四五六七八九十\d]{1,3}\s*[毛角]\s*(?:[零〇一二两三四五六七八九十\d]{1,4}\s*分?)?|\s*[零〇一二两三四五六七八九十\d]{1,4}\s*分|\s*(?:\d{1,2}|[零〇一二两三四五六七八九]{1,2}))?"#
        let pattern = #"(?<![\d.,])"# + head + #"\s*(?:块钱|块|元|圆)"# + tail
        return try? NSRegularExpression(pattern: pattern)
    }()

    private static let regexP3Jiao: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![零〇一二两三四五六七八九十百千万亿\d.,块元圆毛角])(?:\d{1,3}|[零〇一二两三四五六七八九十百]{1,4})\s*(?:毛|角)(?:\s*[零〇一二两三四五六七八九十\d]{1,4}\s*分?)?"#
    )

    private static let regexP3Fen: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![零〇一二两三四五六七八九十百千万亿\d.,块元圆毛角])(?:\d{1,2}|[零〇一二两三四五六七八九十]{1,3})\s*分(?!\s*之)"#
    )

    private static let regexP4: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![\d.,])(?:\d{1,3}(?:,\d{3})+(?:\.\d{1,2})?|\d+\.\d{1,2})(?![\d.])"#
    )

    private static let regexP5: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![\d.,])\d+(?![\d.,])"#
    )

    private static let regexP6: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"[零〇一二两三四五六七八九十百千万亿]{2,}"#
    )

    private static func matches(_ regex: NSRegularExpression?, in text: String) -> [NSTextCheckingResult] {
        guard let regex else { return [] }
        return regex.matches(in: text, options: [], range: NSRange(text.startIndex..<text.endIndex, in: text))
    }

    private static func firstMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        matches(try? NSRegularExpression(pattern: pattern), in: text).first
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let r = match.range(at: index)
        guard r.location != NSNotFound, let sr = Range(r, in: text) else { return nil }
        return String(text[sr])
    }

    private static func substring(of range: NSRange, in text: String) -> String? {
        guard range.location != NSNotFound, let sr = Range(range, in: text) else { return nil }
        return String(text[sr])
    }

    private static func rangesOverlap(_ a: NSRange, _ b: NSRange) -> Bool {
        guard a.length > 0, b.length > 0 else { return false }
        return a.location < b.location + b.length && b.location < a.location + a.length
    }

    private static func character(before utf16Offset: Int, in text: String) -> Character? {
        guard utf16Offset > 0 else { return nil }
        var count = 0
        var lastChar: Character? = nil
        for ch in text {
            if count >= utf16Offset { break }
            lastChar = ch
            count += ch.utf16.count
        }
        return lastChar
    }

    private static func character(atUTF16Offset utf16Offset: Int, in text: String) -> Character? {
        guard utf16Offset >= 0 else { return nil }
        var count = 0
        for ch in text {
            if count == utf16Offset { return ch }
            count += ch.utf16.count
            if count > utf16Offset { return nil }
        }
        return nil
    }

    private static func contextWindow(around range: NSRange, in text: String, before: Int, after: Int) -> (before: String, after: String) {
        guard let r = Range(range, in: text) else { return ("", "") }
        let bStart = text.index(r.lowerBound, offsetBy: -before, limitedBy: text.startIndex) ?? text.startIndex
        let aEnd = text.index(r.upperBound, offsetBy: after, limitedBy: text.endIndex) ?? text.endIndex
        return (String(text[bStart..<r.lowerBound]), String(text[r.upperBound..<aEnd]))
    }

    private static func isExcludedArabicContext(around range: NSRange, digitCount: Int, in text: String) -> Bool {
        let ctx = contextWindow(around: range, in: text, before: 16, after: 10)
        let before = ctx.before
        let after = ctx.after

        if before.hasSuffix(":") || before.hasSuffix("：") || after.hasPrefix(":") || after.hasPrefix("：") {
            return true
        }
        if before.trimmingCharacters(in: .whitespaces).hasSuffix("-") {
            return true
        }
        if before.range(of: #"(?:尾号|卡号|账号|后四位|末四位|卡尾|银行卡号|单号|订单号|编号|手机号|电话号|电话|身份证|卡)\s*:?\s*$"#, options: .regularExpression) != nil {
            return true
        }
        if after.range(of: #"^\s*(?:尾号|卡尾)"#, options: .regularExpression) != nil {
            return true
        }
        // ≥7 位无分隔连续数字且无货币单位 → 银行卡/手机号等长号码
        if digitCount >= 7 {
            return true
        }
        let suffixExcluded = #"^\s*(?:年|月|日|号|点|期|岁|层|楼|倍|%|％|个人|人|个|杯|份|次|天|小时|分钟|件|张|笔|公里|斤|瓶|箱|包|顿|间|晚|折|元|块|圆|毛|角|分)"#
        if after.range(of: suffixExcluded, options: .regularExpression) != nil {
            return true
        }
        if after.range(of: #"^\s*[-/]\s*\d"#, options: .regularExpression) != nil {
            return true
        }
        if before.range(of: #"(?:月|年|第|:|：|周|星期|礼拜)\s*$"#, options: .regularExpression) != nil {
            return true
        }
        if before.range(of: #"(?:\d{4}|\d{1,2})\s*[-/]\s*$"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static func containsMoneyContext(before: String, after: String) -> Bool {
        let words = ["花", "买", "吃", "喝", "付", "实付", "一共", "总共", "合计", "消费", "转", "给", "还", "收", "工资", "赚", "余额", "欠", "剩", "款", "钱"]
        if words.contains(where: { before.contains($0) }) { return true }
        let head = String(after.prefix(2))
        return head.contains("钱") || head.contains("元") || head.contains("块")
    }

    private static func stripLeadingSeparators(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = s.first, "，,。、：:;； ".contains(first) {
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    /// 尾段超长匹配时逐字回退到合法金额短语。
    private static func backtrackedAmount(from raw: String) -> (phrase: String, minor: Int64)? {
        var candidate = raw
        while !candidate.isEmpty {
            if let minor = amountMinor(fromPhrase: candidate) {
                return (candidate, minor)
            }
            candidate = String(candidate.dropLast())
            while let last = candidate.last, last.isWhitespace {
                candidate = String(candidate.dropLast())
            }
        }
        return nil
    }

    private static func chineseDigitsToAscii(_ text: String) -> String? {
        var result = ""
        for ch in text {
            if ch >= "0" && ch <= "9" {
                result.append(ch)
            } else if let mapped = asciiFromChineseDigit[ch] {
                result.append(mapped)
            } else {
                return nil
            }
        }
        return result
    }

    private static func parseSmallNumberToken(_ token: String) -> Int64? {
        let t = token.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        if t.range(of: #"^\d{1,2}$"#, options: .regularExpression) != nil {
            return Int64(t)
        }
        if let ascii = chineseDigitsToAscii(t), (1...2).contains(ascii.count) {
            return Int64(ascii)
        }
        guard let value = parseChineseInteger(t), value >= 0, value < 100 else { return nil }
        return value
    }

    /// 精确阿拉伯小数转分（整数位运算，第 3 位小数四舍五入到分，无 Double、溢出返回 nil）。
    private static func arabicDecimalMinor(_ raw: String) -> Int64? {
        guard raw.range(of: #"^(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?$"#, options: .regularExpression) != nil else { return nil }
        let clean = raw.replacingOccurrences(of: ",", with: "")
        let parts = clean.components(separatedBy: ".")
        guard parts.count <= 2, let yuan = Int64(parts[0]) else { return nil }
        let frac = parts.count == 2 ? parts[1] : ""
        var cents: Int64 = 0
        if frac.count == 1, let d = Int64(frac) {
            cents = d * 10
        } else if frac.count >= 2 {
            let firstTwo = String(frac.prefix(2))
            guard let two = Int64(firstTwo) else { return nil }
            cents = two
            if frac.count >= 3 {
                let thirdIdx = frac.index(frac.startIndex, offsetBy: 2)
                if thirdIdx < frac.endIndex, let third = frac[thirdIdx].wholeNumberValue, third >= 5 {
                    cents += 1
                }
            }
        }
        let (scaled, o1) = yuan.multipliedReportingOverflow(by: 100)
        guard !o1 else { return nil }
        let (sum, o2) = scaled.addingReportingOverflow(cents)
        guard !o2 else { return nil }
        return sum >= 0 ? sum : nil
    }
}
