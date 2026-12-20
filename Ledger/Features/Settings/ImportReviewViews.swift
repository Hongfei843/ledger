import SwiftUI

/// 截图 / 预览用的导入页初始数据；正常使用时为 nil。
struct ImportPreviewSeed {
    let rows: [ImportService.ExternalBillRow]
    let sourceName: String
    let batches: [ImportBatch]
    let fileName: String
}

/// 字段映射预览：来源列 → 轻账字段，一眼看清列去了哪里。
struct ImportFieldMappingList: View {
    let mappings: [ImportFieldMapping]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(mappings) { item in
                HStack(spacing: 6) {
                    Text(item.source)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 72, alignment: .leading)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Text(item.target)
                        .font(.caption.weight(.medium))
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 22)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(item.source) 映射到 \(item.target)")
            }
        }
        .padding(.vertical, 2)
    }
}

/// 导入预览的单行：重复行加暖色底 + 明确徽标，不只靠颜色传达状态。
struct ImportPreviewRow: View {
    let row: ImportService.ExternalBillRow
    let duplicateReason: String?
    var dateText: String

    private var isDuplicate: Bool { duplicateReason != nil }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.payee ?? row.categoryHint)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if let duplicateReason {
                        Text("重复 · \(duplicateReason)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Theme.warning)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.warning.opacity(0.14), in: Capsule())
                            .accessibilityLabel("重复，\(duplicateReason)，导入时跳过")
                    }
                }
                Text("\(dateText) · \(row.categoryHint)\(row.accountRaw.map { " · \($0)" } ?? "")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(row.kind == nil ? "不计" : Money.format(row.amountMinor))
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(
                        row.kind == .income ? Theme.income : (row.kind == nil ? .secondary : .primary)
                    )
                if isDuplicate {
                    Text("将跳过")
                        .font(.caption2)
                        .foregroundStyle(Theme.warning)
                }
            }
        }
        .padding(.vertical, 2)
        .opacity(isDuplicate ? 0.78 : 1)
        .listRowBackground(isDuplicate ? Theme.warning.opacity(0.08) : nil)
    }
}

/// 导入批次历史行：每批独立撤销，30 天内可恢复。
struct ImportBatchHistoryRow: View {
    let batch: ImportBatch
    let message: String?
    let isWorking: Bool
    let onUndo: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(batch.sourceName)
                        .font(.subheadline.weight(.medium))
                    Text("\(BrainCardEngine.dayText(batch.createdAt)) · \(batch.count) 条\(batch.isRevoked ? " · 已撤销" : "")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if batch.isRevoked {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("这批已撤销")
                } else {
                    Button(role: .destructive) {
                        onUndo()
                    } label: {
                        Text("撤销")
                            .font(.footnote.weight(.semibold))
                            .frame(minWidth: 56, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(isWorking)
                    .accessibilityLabel("撤销 \(batch.sourceName) 这批 \(batch.count) 条导入")
                }
            }
            if let message {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}