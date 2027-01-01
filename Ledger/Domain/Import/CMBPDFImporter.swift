import Foundation
import PDFKit

enum CMBPDFError: LocalizedError, Equatable {
    case encryptedPDF
    case noTextLayer
    case invalidPDF
    case noTransactions

    var errorDescription: String? {
        switch self {
        case .encryptedPDF:
            return "该 PDF 有打开密码，请先解密或导出未加密文件"
        case .noTextLayer:
            return "该 PDF 未提取到文字层（可能是扫描件），请改用截图记账"
        case .invalidPDF:
            return "PDF 文件无法打开或已损坏，请重新导出"
        case .noTransactions:
            return "未从这份招行 PDF 中解析到交易明细，请核对文件是否为招行交易流水"
        }
    }
}

/// 招商银行交易流水 PDF 直导。
///
/// 分三层：
/// - `parseLines(pages:)` 纯 Foundation 字符串状态机（不依赖 PDFKit，可单测任意折行与页眉页脚乱序）；
/// - `parseFragments(pages:)` 纯 Foundation 坐标分桶（按 6 列固定左边缘中点切列，解决 PDFKit 折行子片段基线偏高串行带问题）；
/// - `extractRows(from:)` PDFKit 薄壳：同时跑字符串两路与坐标一路，择优返回勾稽最稳的一份。
enum CMBPDFImporter {
    /// 单笔交易（`amountMinor` 保留银行原始带符号口径：支出为负、收入为正）。
    struct Row: Equatable {
        let occurredAt: Date
        let amountMinor: Int64
        let balanceMinor: Int64?
        let currency: String
        let summary: String
        let payee: String?
        let note: String?
        let externalId: String
    }

    struct CMBParseOutput {
        let rows: [Row]
        let accountRaw: String?
        let accountTail: String?
        let checkedPairCount: Int
        let balanceChainMismatchCount: Int
        /// 有汇总行时为 true/false，没有汇总行时为 nil。
        let totalsMatched: Bool?

        /// 已转成统一导入管线行：金额恒正 `abs`，方向 `.expense` / `.income`。
        var externalRows: [ImportService.ExternalBillRow] {
            rows.map { row in
                let kind: CategoryKind = row.amountMinor < 0 ? .expense : .income
                return ImportService.ExternalBillRow(
                    occurredAt: row.occurredAt,
                    externalId: row.externalId,
                    amountMinor: Money.absMinor(row.amountMinor),
                    kind: kind,
                    categoryHint: row.summary,
                    payee: row.payee,
                    note: row.note,
                    accountRaw: accountRaw
                )
            }
        }

        var bankRecords: [BankTableImporter.Record] {
            rows.map { row in
                BankTableImporter.Record(
                    occurredAt: row.occurredAt,
                    amountMinor: row.amountMinor,
                    isIncome: row.amountMinor > 0,
                    summary: row.summary,
                    payee: row.payee ?? "",
                    note: row.note ?? "",
                    accountRaw: accountRaw ?? "",
                    balanceText: row.balanceMinor.map { Money.csvText($0) } ?? "",
                    externalId: row.externalId
                )
            }
        }
    }

    /// 纯 Foundation 坐标文本片段（由 PDFKit `selectionsByLine()` 的 bounds 投影，也可在单测里手造）。
    struct TextFragment: Equatable {
        let text: String
        let minX: Double
        let midY: Double

        init(text: String, minX: Double, midY: Double) {
            self.text = text
            self.minX = minX
            self.midY = midY
        }
    }

    // MARK: - 正则与常量（全部 NSRegularExpression，禁 String.range(of:options:.regularExpression)）

    private static let mainLineRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^([0-9]{4}-[0-9]{2}-[0-9]{2})[\s\u00a0]+([A-Za-z]{3})[\s\u00a0]+([-+−]?[0-9][0-9,]*\.[0-9]{2})[\s\u00a0]+([-]?[0-9][0-9,]*\.[0-9]{2})(?:[ \t\u00a0]+(.*))?$"#,
        options: []
    )

    private static let dateOnlyRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#,
        options: []
    )

    private static let pageNumberRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^\d+\s*/\s*\d+$"#,
        options: []
    )

    private static let summaryTotalRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^([A-Za-z]{3})\s+([-+−]?[0-9][0-9,]*\.[0-9]{2})\s+([-+−]?[0-9][0-9,]*\.[0-9]{2})$"#,
        options: []
    )

    private static let longDigitRunRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\d{6,}"#,
        options: []
    )

    private static let decimalInLineRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\d+\.\d{2}"#,
        options: []
    )

    /// 6 列固定左边缘参考 x（实测招行版式）：记账日期 / 货币 / 交易金额 / 联机余额 / 交易摘要 / 对手信息。
    private static let referenceColumnX: [Double] = [36.0, 98.7, 156.3, 234.7, 307.9, 417.6]

    private static var columnBoundaries: [Double] {
        var result: [Double] = []
        let count = referenceColumnX.count
        if count >= 2 {
            for i in 0..<(count - 1) {
                let leftX: Double = referenceColumnX[i]
                let rightX: Double = referenceColumnX[i + 1]
                let mid: Double = (leftX + rightX) / 2.0
                result.append(mid)
            }
        }
        return result
    }

    private static func columnIndex(forMinX x: Double) -> Int {
        for (index, boundary) in columnBoundaries.enumerated() where x < boundary {
            return index
        }
        return 5
    }

    private static func matches(_ regex: NSRegularExpression?, in text: String) -> Bool {
        guard let regex else { return false }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, options: [], range: range) != nil
    }

    private static func isChineseHeader(_ line: String) -> Bool {
        line.contains("记账日期") && (line.contains("交易金额") || line.contains("货币"))
    }

    private static func isEnglishHeader(_ line: String) -> Bool {
        (line.hasPrefix("Date") && line.contains("Currency")) || line.contains("TransactionAmount")
    }

    private static func isDashLine(_ line: String) -> Bool {
        var compact: [Character] = []
        for scalar in line.unicodeScalars {
            if !scalar.properties.isWhitespace {
                compact.append(Character(scalar))
            }
        }
        guard compact.count >= 5 else { return false }
        let allowed: Set<Character> = ["—", "－", "-", "─", "━", "–"]
        return compact.allSatisfy { allowed.contains($0) }
    }

    private static func normalizeLine(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseSignedMinor(_ raw: String) -> Int64? {
        var text = raw
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "−", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var negative = false
        if text.hasPrefix("-") {
            negative = true
            text.removeFirst()
        } else if text.hasPrefix("+") {
            text.removeFirst()
        }
        guard let value = Money.parse(text), value >= 0 else { return nil }
        return negative ? -value : value
    }

    private static func cleanPayee(fromParts parts: [String]) -> String? {
        let joined = parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { return nil }
        var cleaned = joined
        if let regex = longDigitRunRegex {
            let range = NSRange(location: 0, length: (cleaned as NSString).length)
            cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: " ")
        }
        let tokens = cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let merged = tokens.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ·|,，;；"))
        guard !merged.isEmpty, !BillText.isPlaceholder(merged) else { return nil }
        return merged
    }

    private static func extractOwnTail(from line: String) -> String? {
        let colonRange = line.range(of: "：") ?? line.range(of: ":")
        let target: String
        if let colonRange {
            target = String(line[colonRange.upperBound...])
        } else {
            target = line
        }
        let digits = target.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 }.map { Character($0) }
        guard digits.count >= 4 else { return nil }
        return String(digits.suffix(4))
    }

    private static func stableExternalId(_ parts: [String]) -> String {
        let text = parts.joined(separator: "|")
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return "cmb-" + String(hash, radix: 16)
    }

    // MARK: - 共用汇总与勾稽输出

    private struct Draft {
        let occurredAt: Date
        let amountMinor: Int64
        let balanceMinor: Int64?
        let currency: String
        let summary: String
        var counterpartyParts: [String]
    }

    private struct SummaryTotals {
        var incomeMinor: Int64 = 0
        var expenseMinor: Int64 = 0
        var found = false

        mutating func add(income: Int64, expense: Int64) {
            incomeMinor += income
            expenseMinor += expense
            found = true
        }

        mutating func consume(line: String) {
            guard let regex = summaryTotalRegex,
                  let m = regex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: (line as NSString).length)),
                  m.numberOfRanges >= 4,
                  let r1 = Range(m.range(at: 2), in: line),
                  let r2 = Range(m.range(at: 3), in: line) else { return }
            let inc = parseSignedMinor(String(line[r1])) ?? 0
            let exp = parseSignedMinor(String(line[r2])) ?? 0
            add(income: inc, expense: exp)
        }
    }

    private static func buildOutput(
        drafts: [Draft],
        accountTail: String?,
        totals: SummaryTotals
    ) -> CMBParseOutput {
        let rows: [Row] = drafts.map { d in
            let payee = cleanPayee(fromParts: d.counterpartyParts)
            let noteText = BillText.composeNote([d.summary])
            let extId = stableExternalId([
                String(format: "%.0f", d.occurredAt.timeIntervalSince1970),
                String(d.amountMinor),
                d.balanceMinor.map(String.init) ?? "",
                d.summary,
                payee ?? ""
            ])
            return Row(
                occurredAt: d.occurredAt,
                amountMinor: d.amountMinor,
                balanceMinor: d.balanceMinor,
                currency: d.currency,
                summary: d.summary,
                payee: payee,
                note: noteText,
                externalId: extId
            )
        }

        var checkedPairs = 0
        var mismatchPairs = 0
        if rows.count >= 2 {
            for i in 1..<rows.count {
                if let prev = rows[i - 1].balanceMinor, let cur = rows[i].balanceMinor {
                    checkedPairs += 1
                    if prev + rows[i].amountMinor != cur {
                        mismatchPairs += 1
                    }
                }
            }
        }

        var totalsMatched: Bool? = nil
        if totals.found {
            let sumPos = rows.filter { $0.amountMinor > 0 }.reduce(Int64(0)) { $0 + $1.amountMinor }
            let sumNeg = rows.filter { $0.amountMinor < 0 }.reduce(Int64(0)) { $0 + $1.amountMinor }
            totalsMatched = totals.incomeMinor == sumPos && Money.absMinor(totals.expenseMinor) == Money.absMinor(sumNeg)
        }

        return CMBParseOutput(
            rows: rows,
            accountRaw: accountTail.map { "招商银行储蓄卡(\($0))" },
            accountTail: accountTail,
            checkedPairCount: checkedPairs,
            balanceChainMismatchCount: mismatchPairs,
            totalsMatched: totalsMatched
        )
    }

    // MARK: - 纯函数层 1：字符串行状态机

    static func parse(text: String) throws -> CMBParseOutput {
        let pages = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        return try parseLines(pages: [pages])
    }

    static func parseLines(pages: [[String]]) throws -> CMBParseOutput {
        var nonWhitespaceCount = 0
        for page in pages {
            for line in page {
                nonWhitespaceCount += line.unicodeScalars.filter { !$0.properties.isWhitespace }.count
            }
        }
        guard nonWhitespaceCount >= 10 else {
            throw CMBPDFError.noTextLayer
        }

        var drafts: [Draft] = []
        var accountTail: String?
        var inTable = false
        var expectEnglishHeader = false
        var sawSummaryLabel = false
        var totals = SummaryTotals()

        for pageLines in pages {
            for rawLine in pageLines {
                let line = normalizeLine(rawLine)
                if line.isEmpty { continue }

                // 1. 中文表头 → 进入表区
                if isChineseHeader(line) {
                    inTable = true
                    expectEnglishHeader = true
                    continue
                }

                // 2. 页码行任何状态下都直接跳过（绝不并入上一笔对手续行，也不吞英文表头标记）
                if matches(pageNumberRegex, in: line) { continue }

                // 3. 英文表头直接跳过
                if isEnglishHeader(line) {
                    expectEnglishHeader = false
                    continue
                }

                // 4. 汇总标签 / 长横线立即截断表区（即使横线排在汇总标签之前也能正确停收）
                if line.contains("合并收入") || line.contains("合并支出") {
                    inTable = false
                    expectEnglishHeader = false
                    sawSummaryLabel = true
                    continue
                }
                if isDashLine(line) {
                    inTable = false
                    expectEnglishHeader = false
                    continue
                }

                if expectEnglishHeader {
                    if !matches(mainLineRegex, in: line) {
                        expectEnglishHeader = false
                        continue
                    }
                    expectEnglishHeader = false
                }

                if !inTable {
                    if line.contains("账号：") || line.contains("账号:") {
                        if let tail = extractOwnTail(from: line) {
                            accountTail = tail
                        }
                    }
                    if sawSummaryLabel, matches(summaryTotalRegex, in: line) {
                        totals.consume(line: line)
                    }
                    continue
                }

                // 5. 交易主行锚点
                if let regex = mainLineRegex {
                    let nsRange = NSRange(location: 0, length: (line as NSString).length)
                    if let m = regex.firstMatch(in: line, options: [], range: nsRange), m.numberOfRanges >= 6 {
                        func group(_ idx: Int) -> String {
                            guard idx < m.numberOfRanges, let r = Range(m.range(at: idx), in: line) else { return "" }
                            return String(line[r])
                        }
                        let dateText = group(1)
                        let currency = group(2).uppercased()
                        let amtText = group(3)
                        let balText = group(4)
                        let tailText = group(5)

                        if let occurredAt = BankTableImporter.parseDate(dateText),
                           let signedAmount = parseSignedMinor(amtText), signedAmount != 0 {
                            let balanceMinor = parseSignedMinor(balText)
                            let tokens = tailText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                            let summary = tokens.first ?? ""
                            var cpParts: [String] = []
                            if tokens.count > 1 {
                                cpParts.append(tokens.dropFirst().joined(separator: " "))
                            }
                            drafts.append(Draft(
                                occurredAt: occurredAt,
                                amountMinor: signedAmount,
                                balanceMinor: balanceMinor,
                                currency: currency,
                                summary: summary,
                                counterpartyParts: cpParts
                            ))
                            continue
                        }
                    }
                }

                // 6. 续行：属于上一笔对手信息（金额绝不从续行读）
                guard !drafts.isEmpty else { continue }
                if line == "币种" || line.contains("www.") || line.contains("cmbchina") || line.hasPrefix("温馨提示") {
                    continue
                }
                if matches(decimalInLineRegex, in: line) { continue }
                drafts[drafts.count - 1].counterpartyParts.append(line)
            }
        }

        guard !drafts.isEmpty else {
            throw CMBPDFError.noTransactions
        }
        return buildOutput(drafts: drafts, accountTail: accountTail, totals: totals)
    }

    // MARK: - 纯函数层 2：坐标分桶（解决对手信息首折行基线偏高串行带）

    static func parseFragments(pages: [[TextFragment]]) throws -> CMBParseOutput {
        var totalChars = 0
        var drafts: [Draft] = []
        var accountTail: String?
        var totals = SummaryTotals()

        // 表头单元格单词（横排拆开时逐词跳过，避免落进列桶）
        let headerTokens: Set<String> = [
            "记账日期", "货币", "交易金额", "联机余额", "交易摘要", "对手信息",
            "Date", "Currency", "TransactionAmount", "Transaction Amount", "Balance",
            "Transaction Summary", "Counterparty", "币种"
        ]

        for pageFragments in pages {
            let cleaned: [TextFragment] = pageFragments.compactMap { f in
                let t = normalizeLine(f.text)
                guard !t.isEmpty else { return nil }
                totalChars += t.count
                return TextFragment(text: t, minX: f.minX, midY: f.midY)
            }

            // 先收集页内汇总标签/汇总数值行与页首账号（不受行带影响）
            var sawSummaryLabelOnPage = false
            let nonFurniture = cleaned.filter { f in
                let t = f.text
                if isDashLine(t) || matches(pageNumberRegex, in: t) { return false }
                if isChineseHeader(t) || isEnglishHeader(t) || headerTokens.contains(t) { return false }
                if t.contains("合并收入") || t.contains("合并支出") {
                    sawSummaryLabelOnPage = true
                    return false
                }
                if matches(summaryTotalRegex, in: t) {
                    if sawSummaryLabelOnPage || t.hasPrefix("CNY ") { totals.consume(line: t) }
                    return false
                }
                return true
            }

            // 候选主行日期锚点：minX < 80 且独立 YYYY-MM-DD 且同行（±4pt）有交易金额列数值
            let amountFragments = nonFurniture.filter { f in
                columnIndex(forMinX: f.minX) == 2 && f.text.contains(".") && parseSignedMinor(f.text) != nil
            }
            var anchors: [(text: String, date: Date, midY: Double)] = []
            for f in nonFurniture where f.minX < 80 && matches(dateOnlyRegex, in: f.text) {
                guard let date = BankTableImporter.parseDate(f.text) else { continue }
                let hasAmountOnBaseline = amountFragments.contains { abs($0.midY - f.midY) <= 4.0 }
                guard hasAmountOnBaseline else { continue } // 排除表前账期行 DATE -- DATE
                anchors.append((text: f.text, date: date, midY: f.midY))
            }
            guard !anchors.isEmpty else { continue }

            // 视觉排序：先按 midY 从高到低排
            anchors.sort { $0.midY > $1.midY }

            // 顺序自检：检查日期是否整体递减（若递减说明坐标系 y 方向与预期相反，反转阅读顺序）
            var ascPairs = 0
            var descPairs = 0
            if anchors.count >= 2 {
                for i in 0..<(anchors.count - 1) {
                    if anchors[i].date <= anchors[i + 1].date { ascPairs += 1 }
                    if anchors[i].date >= anchors[i + 1].date { descPairs += 1 }
                }
            }
            let reverseReadingOrder = descPairs > ascPairs

            // 用相邻视觉主行 midY 中点划分行带（外层按典型行距一半外扩，避免吞页眉页脚）
            let n = anchors.count
            func spacing(at i: Int) -> Double {
                guard n >= 2 else { return 24 }
                if i < n - 1 { return max(14, abs(anchors[i].midY - anchors[i + 1].midY)) }
                return max(14, abs(anchors[i].midY - anchors[i - 1].midY))
            }

            struct Band {
                let anchor: (text: String, date: Date, midY: Double)
                let upper: Double
                let lower: Double
                let isLastVisual: Bool
            }
            var bands: [Band] = []
            for i in 0..<n {
                let cur = anchors[i].midY
                let upper = i == 0 ? cur + spacing(at: i) * 0.62 : (anchors[i - 1].midY + cur) / 2.0
                let lower = i == n - 1 ? cur - spacing(at: i) * 0.62 : (cur + anchors[i + 1].midY) / 2.0
                bands.append(Band(anchor: anchors[i], upper: upper, lower: lower, isLastVisual: i == n - 1))
            }

            // 阅读顺序（时间非递减方向）：若反转则行带数组同步反转，桶内排序方向也跟着反转
            let orderedBands: [Band] = reverseReadingOrder ? bands.reversed() : bands
            let readingSortsDescendingMidY = !reverseReadingOrder

            func isInsideAnyBand(_ midY: Double) -> Bool {
                for band in bands {
                    if band.isLastVisual {
                        if midY <= band.upper && midY >= band.lower { return true }
                    } else if midY <= band.upper && midY > band.lower {
                        return true
                    }
                }
                return false
            }

            for band in orderedBands {
                var buckets: [[(text: String, midY: Double)]] = Array(repeating: [], count: 6)
                for f in nonFurniture {
                    let inBand: Bool
                    if band.isLastVisual {
                        inBand = f.midY <= band.upper && f.midY >= band.lower
                    } else {
                        inBand = f.midY <= band.upper && f.midY > band.lower
                    }
                    guard inBand else { continue }
                    buckets[columnIndex(forMinX: f.minX)].append((f.text, f.midY))
                }

                func sortedBucket(_ col: Int) -> [String] {
                    let sorted = buckets[col].sorted { a, b in
                        readingSortsDescendingMidY ? a.midY > b.midY : a.midY < b.midY
                    }
                    return sorted.map(\.text)
                }

                let amountBucket = sortedBucket(2)
                let amountText = amountBucket.joined(separator: "")
                guard let amountMinor = parseSignedMinor(amountText), amountMinor != 0 else { continue }

                let balanceBucket = sortedBucket(3)
                let balanceMinor = balanceBucket.isEmpty ? nil : parseSignedMinor(balanceBucket.joined(separator: ""))
                let summaryRaw = sortedBucket(4).joined(separator: " ")
                let summary = BillText.normalized(summaryRaw).isEmpty ? "交易" : BillText.normalized(summaryRaw)
                let cpTexts = sortedBucket(5)

                drafts.append(Draft(
                    occurredAt: band.anchor.date,
                    amountMinor: amountMinor,
                    balanceMinor: balanceMinor,
                    currency: "CNY",
                    summary: summary,
                    counterpartyParts: cpTexts
                ))
            }

            // 表外片段（不在任何行带内）里重组账号与汇总行，绝不混入交易行
            let outsideBand = nonFurniture.filter { !isInsideAnyBand($0.midY) }
            for f in outsideBand where f.minX < 120 {
                if f.text.contains("账号：") || f.text.contains("账号:") {
                    if let tail = extractOwnTail(from: f.text) {
                        accountTail = tail
                    } else {
                        let lineMates = outsideBand
                            .filter { abs($0.midY - f.midY) <= 3.0 && $0.minX < 260 }
                            .sorted { $0.minX < $1.minX }
                            .map(\.text)
                            .joined(separator: "")
                        if let tail = extractOwnTail(from: lineMates) { accountTail = tail }
                    }
                }
            }
            for anchorF in outsideBand where anchorF.text.hasPrefix("CNY") && anchorF.text.count <= 6 {
                let sameLine = outsideBand
                    .filter { abs($0.midY - anchorF.midY) <= 3.0 && columnIndex(forMinX: $0.minX) >= 1 && columnIndex(forMinX: $0.minX) <= 3 }
                    .sorted { $0.minX < $1.minX }
                    .map(\.text)
                let joined = (["CNY"] + sameLine.filter { $0 != "CNY" }).joined(separator: " ")
                if matches(summaryTotalRegex, in: joined) {
                    totals.consume(line: joined)
                }
            }
        }

        guard !drafts.isEmpty else {
            if totalChars < 80 { throw CMBPDFError.noTextLayer }
            throw CMBPDFError.noTransactions
        }
        return buildOutput(drafts: drafts, accountTail: accountTail, totals: totals)
    }

    // MARK: - PDFKit 薄壳（三路择优：mismatch 少 → 笔数多 → 合计匹配）

    static func extractRows(from data: Data) throws -> CMBParseOutput {
        guard let document = PDFDocument(data: data) else {
            throw CMBPDFError.invalidPDF
        }
        if document.isLocked {
            throw CMBPDFError.encryptedPDF
        }

        var pagesA: [[String]] = []
        var pagesB: [[String]] = []
        var pagesFragments: [[TextFragment]] = []
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else {
                pagesA.append([])
                pagesB.append([])
                pagesFragments.append([])
                continue
            }
            let rawString = page.string ?? ""
            pagesA.append(rawString.components(separatedBy: CharacterSet.newlines))

            // 路 B：iOS PDFKit 无 macOS 的 selectionsByLine()，改用 selectionForLine(at:) 沿页高自上而下按 2pt 扫描并去重视觉行
            let pageHeight = Double(page.bounds(for: .mediaBox).height)
            var visualLines: [String] = []
            var lastMinY: Double = .infinity
            var scanY = pageHeight - 1.0
            while scanY >= 0 {
                if let sel = page.selectionForLine(at: CGPoint(x: 40, y: scanY)) {
                    let rect = sel.bounds(for: page)
                    let minY = Double(rect.minY)
                    if abs(minY - lastMinY) > 2.5, let s = sel.string, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        visualLines.append(s)
                        lastMinY = minY
                    }
                }
                scanY -= 2.0
            }
            pagesB.append(visualLines)

            // 路 C：用 numberOfCharacters + characterBounds(at:) 按视觉带与列间距聚合带准确 minX/midY 的字符片段（供坐标分桶）
            let ns = rawString as NSString
            let charCount = min(page.numberOfCharacters, ns.length)
            var fragments: [TextFragment] = []
            var buf: [UInt16] = []
            var segMinX = 0.0
            var segMaxX = 0.0
            var segSumMidY = 0.0
            var segChars = 0

            func flushSegment() {
                guard !buf.isEmpty, segChars > 0 else { return }
                let decoded = String(decoding: buf, as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !decoded.isEmpty {
                    fragments.append(TextFragment(text: decoded, minX: segMinX, midY: segSumMidY / Double(segChars)))
                }
                buf.removeAll(keepingCapacity: true)
                segChars = 0
                segSumMidY = 0
            }

            for idx in 0..<charCount {
                let u = ns.character(at: idx)
                let rect = page.characterBounds(at: idx)
                let minX = Double(rect.minX)
                let maxX = Double(rect.maxX)
                let midY = Double(rect.midY)
                if u == 0x0A || u == 0x0D || u == 0x2028 || u == 0x2029 {
                    flushSegment()
                    continue
                }
                // 跳过纯空白字符（空白形成的间距由 maxX/minX 间隔拆段自然保留）
                if let scalar = Unicode.Scalar(UInt32(u)), Character(scalar).isWhitespace, !(0xD800...0xDBFF).contains(u) {
                    continue
                }
                if segChars > 0 {
                    let lastAvgY = segSumMidY / Double(segChars)
                    if abs(midY - lastAvgY) > 2.5 || minX - segMaxX > 3.5 || minX < segMinX - 2.0 {
                        flushSegment()
                    }
                }
                if segChars == 0 {
                    segMinX = minX
                    segMaxX = maxX
                    segSumMidY = midY
                } else {
                    segMinX = min(segMinX, minX)
                    segMaxX = max(segMaxX, maxX)
                    segSumMidY += midY
                }
                segChars += 1
                buf.append(u)
            }
            flushSegment()
            pagesFragments.append(fragments)
        }

        let totalTextLength = pagesA.joined().reduce(0) { $0 + $1.count }
        guard totalTextLength >= 80 else {
            throw CMBPDFError.noTextLayer
        }

        var candidates: [CMBParseOutput] = []
        if let a = try? parseLines(pages: pagesA), !a.rows.isEmpty { candidates.append(a) }
        if let b = try? parseLines(pages: pagesB), !b.rows.isEmpty { candidates.append(b) }
        if let c = try? parseFragments(pages: pagesFragments), !c.rows.isEmpty { candidates.append(c) }

        func totalsRank(_ value: Bool?) -> Int {
            switch value {
            case .some(true): return 2
            case .some(false): return 0
            case .none: return 1
            }
        }

        func isBetter(_ candidate: CMBParseOutput, than other: CMBParseOutput) -> Bool {
            if candidate.balanceChainMismatchCount != other.balanceChainMismatchCount {
                return candidate.balanceChainMismatchCount < other.balanceChainMismatchCount
            }
            if candidate.rows.count != other.rows.count {
                return candidate.rows.count > other.rows.count
            }
            return totalsRank(candidate.totalsMatched) > totalsRank(other.totalsMatched)
        }

        var best: CMBParseOutput? = nil
        for candidate in candidates {
            if let current = best {
                if isBetter(candidate, than: current) { best = candidate }
            } else {
                best = candidate
            }
        }

        guard let output = best, !output.rows.isEmpty else {
            throw CMBPDFError.noTextLayer
        }
        return output
    }
}
