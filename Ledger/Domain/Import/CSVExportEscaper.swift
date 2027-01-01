import Foundation

/// 共享 CSV 字段转义（防 Excel / Numbers 公式注入）。
///
/// 规则：
/// - 去掉前导空白（空格 / Tab 等）后的首字符若是 `=`、`+`、`@`，统一在最外层前加 `'`；
/// - 首字符是 `-` 时，只有「合法纯数字负数」（如 `-100.00`）保持原样，避免破坏金额导出；
///   `-2+3`、`-HYPERLINK(...)` 等非纯数值一律加 `'` 防注入；
/// - 完成防注入判定后，再按标准 CSV 规则处理逗号、双引号、换行。
enum CSVExportEscaper {
    static func escapeField(_ value: String) -> String {
        var text = value
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first {
            let dangerous: Bool
            switch first {
            case "=", "+", "@":
                dangerous = true
            case "-":
                dangerous = !isPlainNumericNegative(trimmed)
            default:
                dangerous = false
            }
            if dangerous {
                text = "'" + text
            }
        }
        if text.contains(",") || text.contains("\"") || text.contains("\n") {
            return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return text
    }

    private static func isPlainNumericNegative(_ trimmed: String) -> Bool {
        guard trimmed.hasPrefix("-"), trimmed.count >= 2 else { return false }
        for scalar in trimmed.unicodeScalars.dropFirst() {
            let v = scalar.value
            guard (v >= 48 && v <= 57) || v == 46 else { return false }
        }
        return Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")) != nil
    }
}
