import Foundation

/// 「记一笔」里的纯文本与金额输入规则（从 EntrySheet 抽取，便于单测与复用）。
enum EntryInputRules {

    // MARK: - 二级标签（写进备注的前缀）

    static func applyingSubcategory(_ next: String, to raw: String, previous: String?) -> String {
        // 优先按「本次会话选过的标签」摘：上一版只按名字表摘，
        // 名字表里没有的（比如从旧数据带过来的）就摘不掉，会一路叠上去。
        var text = raw
        if let previous {
            // 备注里正好只剩这个标签本身时，剥掉就是空字符串。
            text = text == previous ? "" : removingSubcategory(previous, from: text)
        } else {
            text = removingKnownSubcategoryPrefixes(from: text)
        }
        if previous == next { return text }
        return text.isEmpty ? next : "\(next) · \(text)"
    }

    static func removingSubcategory(_ name: String, from raw: String) -> String {
        let prefix = name + " · "
        return raw.hasPrefix(prefix) ? String(raw.dropFirst(prefix.count)) : raw
    }

    static func removingKnownSubcategoryPrefixes(from raw: String) -> String {
        // 历史兼容：剥离以冻结的历史二级标签全集为准，不受新一级分类下提示词表重组影响。
        let names = SeedData.allSubcategoryNames
        var text = raw
        while let separator = text.range(of: " · "),
              names.contains(String(text[text.startIndex..<separator.lowerBound])) {
            text = String(text[separator.upperBound...])
        }
        return text
    }

    // MARK: - 金额加减

    /// 加减运算：溢出时饱和到 Int64 极值，不做 trap。
    static func applyOperation(_ op: String, acc: Int64, value: Int64) -> Int64 {
        switch op {
        case "+":
            let (sum, overflow) = acc.addingReportingOverflow(value)
            return overflow ? Int64.max : sum
        case "-":
            let (diff, overflow) = acc.subtractingReportingOverflow(value)
            return overflow ? Int64.min : diff
        default:
            return value
        }
    }
}
