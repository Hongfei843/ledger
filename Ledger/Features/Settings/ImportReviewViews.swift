import SwiftUI
import SwiftData
import UIKit

/// 截图 / 预览用的导入页初始数据；正常使用时为 nil。
/// M3-C：默认 `initialStep = 2`，让既有 4 参数构造 `25-import-preview` 直接落在第 2 步解析预览页。
struct ImportPreviewSeed {
    let rows: [ImportService.ExternalBillRow]
    let sourceName: String
    let batches: [ImportBatch]
    let fileName: String
    var initialStep: Int = 2
    var previewSelectionMode: Bool = false
    var previewSourceRaw: String = "wechat"

    init(
        rows: [ImportService.ExternalBillRow],
        sourceName: String,
        batches: [ImportBatch],
        fileName: String,
        initialStep: Int = 2,
        previewSelectionMode: Bool = false,
        previewSourceRaw: String = "wechat"
    ) {
        self.rows = rows
        self.sourceName = sourceName
        self.batches = batches
        self.fileName = fileName
        self.initialStep = initialStep
        self.previewSelectionMode = previewSelectionMode
        self.previewSourceRaw = previewSourceRaw
    }
}

/// 导入来源（两步导入第 1 步显式选择）。
enum ImportSourceChoice: String, CaseIterable, Identifiable {
    case wechat
    case alipay
    case cookie
    case ccb
    case cmb
    case standard

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .wechat: return "微信"
        case .alipay: return "支付宝"
        case .cookie: return "Cookie 记账"
        case .ccb: return "建行"
        case .cmb: return "招行"
        case .standard: return "标准模板 CSV"
        }
    }

    var supportedDescription: String {
        switch self {
        case .wechat: return "支持微信支付导出的 .xlsx 文件（表头含交易时间 / 交易单号）"
        case .alipay: return "支持支付宝导出的交易明细 .csv 文件（GB18030 / UTF-8）"
        case .cookie: return "支持 Cookie 记账导出的 CSV（含一级/二级分类、卡包）"
        case .ccb: return "支持建行 .xls（BIFF8 直读，本行卡尾自动识别）或银行表格文本 .csv/.tsv"
        case .cmb: return "支持招行交易流水 .pdf（文字型 PDF 直导 + 余额勾稽）"
        case .standard: return "支持轻账标准模板 CSV（时间,收支,一级分类,金额,备注,账户,交易单号）"
        }
    }

    var expectedExtensions: [String] {
        switch self {
        case .wechat: return ["xlsx", "csv"]
        case .alipay: return ["csv"]
        case .cookie: return ["csv"]
        case .ccb: return ["xls", "csv", "tsv", "txt"]
        case .cmb: return ["pdf"]
        case .standard: return ["csv"]
        }
    }

    static func from(name: String) -> ImportSourceChoice? {
        let lower = name.lowercased()
        if lower.contains("微信") || lower == "wechat" { return .wechat }
        if lower.contains("支付宝") || lower == "alipay" { return .alipay }
        if lower.contains("cookie") { return .cookie }
        if lower.contains("建设") || lower.contains("ccb") { return .ccb }
        if lower.contains("招商") || lower == "cmb" { return .cmb }
        if lower.contains("模板") || lower == "standard" { return .standard }
        return nil
    }
}

// MARK: - 字段映射与历史行（保留原有组件）

struct ImportFieldMappingList: View {
    let mappings: [ImportFieldMapping]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(mappings) { item in
                HStack(spacing: 6) {
                    Text(item.source)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(minWidth: 72, alignment: .leading)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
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
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(row.kind == nil ? "不计" : Money.format(row.amountMinor))
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(
                        row.kind == .income ? Theme.income : (row.kind == nil ? Theme.textSecondary : Color.primary)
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
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 0)
                if batch.isRevoked {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.textSecondary)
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
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 第 1 步子页面（独立组件，避免 ImportView.swift 出现多个 LedgerPushHeader）

/// 导入记录 sheet：批次撤销 + 轻账文件夹读取 + 剪贴板粘贴。
struct ImportRecordsSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    let batches: [ImportBatch]
    @Binding var batchMessages: [UUID: String]
    let isWorking: Bool
    let inboxFiles: [InboxFile]
    let onUndo: (ImportBatch) -> Void
    let onRefreshInbox: () -> Void
    let onPickInboxFile: (InboxFile) -> Void
    let onPasteClipboard: () -> Void

    @State private var pendingUndoBatch: ImportBatch?
    @State private var liveBatches: [ImportBatch]?
    @State private var importedLedgerSummary: (count: Int, totalMinor: Int64)?

    private var shownBatches: [ImportBatch] {
        liveBatches ?? batches
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("导入记录与更多方式", mode: .sheet) {
                    Button("完成") { dismiss() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.xl) {
                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            Text("导入批次（30 天内可撤销）")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                            if shownBatches.isEmpty {
                                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                                    Text("还没有可撤销的导入批次")
                                        .font(Theme.Fonts.footnote)
                                        .foregroundStyle(Theme.textSecondary)
                                    if let summary = importedLedgerSummary, summary.count > 0 {
                                        Text("账本内已有 \(summary.count) 笔导入流水（合计 \(Money.format(summary.totalMinor))）。早期批次的撤销索引未保留，可在「明细」中管理。")
                                            .font(Theme.Fonts.small)
                                            .foregroundStyle(Theme.textSecondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .padding(Theme.Spacing.m)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .cardStyle()
                            } else {
                                VStack(spacing: 0) {
                                    ForEach(Array(shownBatches.enumerated()), id: \.element.id) { index, batch in
                                        ImportBatchHistoryRow(
                                            batch: batch,
                                            message: batchMessages[batch.id],
                                            isWorking: isWorking
                                        ) {
                                            pendingUndoBatch = batch
                                        }
                                        if index < shownBatches.count - 1 {
                                            LedgerHairline()
                                        }
                                    }
                                }
                                .padding(.horizontal, Theme.Spacing.l)
                                .padding(.vertical, Theme.Spacing.xs)
                                .cardStyle()
                            }
                        }

                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            HStack {
                                Text("从「轻账」文件夹读取")
                                    .font(Theme.Fonts.small)
                                    .foregroundStyle(Theme.textSecondary)
                                Spacer()
                                Button("刷新") { reloadLocalState(); onRefreshInbox() }
                                    .font(Theme.Fonts.smallStrong)
                                    .foregroundStyle(Theme.accent)
                                    .frame(minHeight: 44)
                            }
                            if inboxFiles.isEmpty {
                                Text("把账单文件放进「文件 App → 我的 iPhone → 轻账 → 导入」，支持 csv / xlsx / xls / pdf。")
                                    .font(Theme.Fonts.footnote)
                                    .foregroundStyle(Theme.textSecondary)
                                    .padding(Theme.Spacing.l)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .cardStyle()
                            } else {
                                VStack(spacing: 0) {
                                    ForEach(Array(inboxFiles.enumerated()), id: \.element.id) { index, file in
                                        Button {
                                            onPickInboxFile(file)
                                        } label: {
                                            HStack(spacing: Theme.Spacing.m) {
                                                Image(systemName: file.kind.systemImage)
                                                    .foregroundStyle(Theme.accent)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(file.name)
                                                        .font(Theme.Fonts.rowTitle)
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                    Text("\(file.sizeText) · \(file.modifiedText)")
                                                        .font(Theme.Fonts.small)
                                                        .foregroundStyle(Theme.textSecondary)
                                                }
                                                Spacer(minLength: 0)
                                                Image(systemName: "chevron.right")
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(Theme.textTertiary)
                                            }
                                            .padding(.horizontal, Theme.Spacing.l)
                                            .frame(minHeight: 52)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        if index < inboxFiles.count - 1 {
                                            LedgerHairline(leading: Theme.Spacing.l)
                                        }
                                    }
                                }
                                .cardStyle()
                            }
                        }

                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            Text("剪贴板")
                                .font(Theme.Fonts.small)
                                .foregroundStyle(Theme.textSecondary)
                            Button {
                                onPasteClipboard()
                            } label: {
                                HStack(spacing: Theme.Spacing.m) {
                                    Image(systemName: "doc.on.clipboard")
                                        .foregroundStyle(Theme.accent)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("从剪贴板粘贴账单文本")
                                            .font(Theme.Fonts.rowTitleStrong)
                                            .foregroundStyle(.primary)
                                        Text("支持 CSV / 银行复制表格，自动识别来源并进入预览，不会直接写库")
                                            .font(Theme.Fonts.small)
                                            .foregroundStyle(Theme.textSecondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(Theme.Spacing.l)
                                .frame(minHeight: 56)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .cardStyle()
                        }
                    }
                    .padding(Theme.Spacing.l)
                }
                .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear { reloadLocalState() }
            .onChange(of: batches.count) { _, _ in liveBatches = ImportBatchStore.load() }
            .alert("撤销这批导入？", isPresented: Binding(
                get: { pendingUndoBatch != nil },
                set: { if !$0 { pendingUndoBatch = nil } }
            )) {
                Button("撤销这批", role: .destructive) {
                    if let batch = pendingUndoBatch {
                        pendingUndoBatch = nil
                        onUndo(batch)
                        reloadLocalState()
                    }
                }
                Button("取消", role: .cancel) { pendingUndoBatch = nil }
            } message: {
                Text("将把这一批 \(pendingUndoBatch?.count ?? 0) 条流水移入回收站，30 天内可恢复。")
            }
        }
    }

    private func reloadLocalState() {
        let latest = ImportBatchStore.load()
        liveBatches = latest
        let all = (try? modelContext.fetch(FetchDescriptor<Txn>())) ?? []
        let liveImported = all.filter { $0.deletedAt == nil && $0.source == .imported }
        let total = liveImported.reduce(Int64(0)) { acc, t in
            (t.type == .expense || t.type == .income) ? acc + t.amountMinor : acc
        }
        importedLedgerSummary = (liveImported.count, total)
    }
}

/// 来源选择 sheet（6 个明确来源，逐项说明支持的扩展名）。
struct ImportSourcePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let selected: ImportSourceChoice?
    let onSelect: (ImportSourceChoice) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("选择来源", mode: .sheet) {
                    Button("关闭") { dismiss() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule()
                }
                ScrollView {
                    VStack(spacing: Theme.Spacing.m) {
                        ForEach(ImportSourceChoice.allCases) { choice in
                            Button {
                                onSelect(choice)
                                dismiss()
                            } label: {
                                HStack(spacing: Theme.Spacing.m) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(choice.displayName)
                                            .font(Theme.Fonts.rowTitleStrong)
                                            .foregroundStyle(.primary)
                                        Text(choice.supportedDescription)
                                            .font(Theme.Fonts.small)
                                            .foregroundStyle(Theme.textSecondary)
                                            .multilineTextAlignment(.leading)
                                    }
                                    Spacer(minLength: Theme.Spacing.s)
                                    Image(systemName: selected == choice ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 20))
                                        .foregroundStyle(selected == choice ? Theme.accent : Theme.textTertiary)
                                }
                                .padding(Theme.Spacing.l)
                                .frame(minHeight: 60)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .cardStyle()
                        }
                    }
                    .padding(Theme.Spacing.l)
                }
                .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

/// 账本 / 账户选择 sheet（白卡列表）。
struct ImportAccountPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let accounts: [Account]
    let selectedId: UUID?
    let onSelect: (UUID) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader(title, mode: .sheet) {
                    Button("关闭") { dismiss() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule()
                }
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                            Button {
                                onSelect(account.id)
                                dismiss()
                            } label: {
                                HStack(spacing: Theme.Spacing.m) {
                                    Image(systemName: account.type.iconSymbol)
                                        .foregroundStyle(Theme.accent)
                                        .frame(width: 24)
                                    Text(account.displayName)
                                        .font(Theme.Fonts.rowTitle)
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 0)
                                    if account.id == selectedId {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Theme.accent)
                                    }
                                }
                                .padding(.horizontal, Theme.Spacing.l)
                                .frame(minHeight: 50)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if index < accounts.count - 1 {
                                LedgerHairline(leading: Theme.Spacing.l)
                            }
                        }
                    }
                    .cardStyle()
                    .padding(Theme.Spacing.l)
                }
                .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

struct ImportBookPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let books: [Book]
    let selectedId: UUID?
    let onSelect: (UUID) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("选择账本", mode: .sheet) {
                    Button("关闭") { dismiss() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule()
                }
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                            Button {
                                onSelect(book.id)
                                dismiss()
                            } label: {
                                HStack(spacing: Theme.Spacing.m) {
                                    Text(book.iconEmoji)
                                    Text(book.name)
                                        .font(Theme.Fonts.rowTitle)
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 0)
                                    if book.id == selectedId {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Theme.accent)
                                    }
                                }
                                .padding(.horizontal, Theme.Spacing.l)
                                .frame(minHeight: 50)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if index < books.count - 1 {
                                LedgerHairline(leading: Theme.Spacing.l)
                            }
                        }
                    }
                    .cardStyle()
                    .padding(Theme.Spacing.l)
                }
                .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

struct ImportHelpSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                LedgerPushHeader("导入说明", mode: .sheet) {
                    Button("知道了") { dismiss() }
                        .buttonStyle(.plain)
                        .ledgerHeaderCapsule()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                        ForEach(ImportSourceChoice.allCases) { choice in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(choice.displayName)
                                    .font(Theme.Fonts.rowTitleStrong)
                                Text(choice.supportedDescription)
                                    .font(Theme.Fonts.footnote)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                        }
                        Text("导入分两步：第 1 步选文件与来源后点「解析并预览」，第 2 步核对分类与重复提示，确认无误后点「确定导入」才真正写入账本。微信个人转账默认归「人情往来」消费；提现与本人账户互转默认记为「转账」，不进收支统计。")
                            .font(Theme.Fonts.footnote)
                            .foregroundStyle(Theme.textSecondary)
                            .lineSpacing(3)
                    }
                    .padding(Theme.Spacing.l)
                }
                .background(Theme.pageBackground)
            }
            .background(Theme.pageBackground)
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

/// 系统分享面板封装（模板 CSV 导出用）。
struct LedgerShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
