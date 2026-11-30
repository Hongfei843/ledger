import Foundation
import UIKit

/// 消费月报 PDF：A4 单页，头像/分类/大额/每日收支，可直接发家人或存进「文件」。
enum MonthlyReportPDF {
    static func make(_ report: MonthlyReport, monthTitle: String) -> Data {
        let pageRect = CGRect(x: 0, y: 0, width: 595, height: 842)
        let margin: CGFloat = 40
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)

        return renderer.pdfData { context in
            context.beginPage()
            var y: CGFloat = margin

            func draw(_ text: String, font: UIFont, color: UIColor = .black, spacing: CGFloat = 6) {
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                let bounding = (text as NSString).boundingRect(
                    with: CGSize(width: pageRect.width - margin * 2, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin],
                    attributes: attributes,
                    context: nil
                )
                if y + bounding.height > pageRect.height - margin {
                    context.beginPage()
                    y = margin
                }
                (text as NSString).draw(
                    with: CGRect(x: margin, y: y, width: pageRect.width - margin * 2, height: bounding.height),
                    options: [.usesLineFragmentOrigin],
                    attributes: attributes,
                    context: nil
                )
                y += bounding.height + spacing
            }

            draw("轻账月报 · \(monthTitle)", font: .boldSystemFont(ofSize: 22), spacing: 14)
            draw(
                "生成时间 \(DateFormatter.ledgerDateTime.string(from: Date()))",
                font: .systemFont(ofSize: 10),
                color: .gray,
                spacing: 16
            )

            draw("收支汇总", font: .boldSystemFont(ofSize: 15), spacing: 8)
            draw("本月 \(report.txnsCount) 笔流水", font: .systemFont(ofSize: 12))
            draw("收入 \(Money.format(report.incomeMinor))　支出 \(Money.format(report.expenseMinor))", font: .systemFont(ofSize: 12))
            if report.netMinor >= 0 {
                draw("结余 \(Money.format(report.netMinor))", font: .systemFont(ofSize: 12))
            } else {
                draw("超支 \(Money.format(-report.netMinor))", font: .systemFont(ofSize: 12), color: .systemRed)
            }
            if let rate = report.savingsRatePercent {
                draw("储蓄率 \(rate)%", font: .systemFont(ofSize: 12))
            }
            if let change = report.expenseChangePercent {
                let text = change >= 0 ? "支出比上月多 \(change)%" : "支出比上月少 \(abs(change))%"
                draw(text, font: .systemFont(ofSize: 12), color: change >= 0 ? .systemOrange : .systemGreen)
            }
            y += 10

            if !report.categories.isEmpty {
                draw("分类排行", font: .boldSystemFont(ofSize: 15), spacing: 8)
                for category in report.categories.prefix(8) {
                    let percent = Int((category.share * 100).rounded())
                    draw(
                        "· \(category.emoji) \(category.name)：\(Money.format(category.amountMinor))（\(percent)%）",
                        font: .systemFont(ofSize: 12),
                        spacing: 4
                    )
                }
                y += 10
            }

            if !report.topExpenses.isEmpty {
                draw("金额最大的几笔", font: .boldSystemFont(ofSize: 15), spacing: 8)
                for item in report.topExpenses.prefix(8) {
                    let day = DateFormatter.ledgerShort.string(from: item.occurredAt)
                    draw(
                        "\(day)　\(item.payee)　\(item.categoryName)　\(Money.format(item.amountMinor))",
                        font: .systemFont(ofSize: 12),
                        spacing: 4
                    )
                }
                y += 10
            }

            let activeDays = report.days.filter { $0.expenseMinor > 0 || $0.incomeMinor > 0 }
            if !activeDays.isEmpty {
                draw("每日收支", font: .boldSystemFont(ofSize: 15), spacing: 8)
                for day in activeDays {
                    let label = DateFormatter.ledgerShort.string(from: day.day)
                    draw(
                        "\(label)　支出 \(Money.format(day.expenseMinor))　收入 \(Money.format(day.incomeMinor))",
                        font: .systemFont(ofSize: 11),
                        spacing: 3
                    )
                }
            }
        }
    }
}
