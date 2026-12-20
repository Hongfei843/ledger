import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import UIKit

struct ImportView: View {
    /// 从首页快捷入口以 sheet 打开时显示「关闭」
    var showsCloseButton: Bool = false

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var accounts: [Account]
    @Query private var books: [Book]
    @Query private var allTxns: [Txn]
    @State private var batches: [ImportBatch] = ImportBatchStore.load()
    @State private var batchMessages: [UUID: String] = [:]
    /// 整批撤销前的二次确认：破坏性操作不能一点即执行。
    @State private var pendingUndoBatch: ImportBatch?

    @State private var showPicker = false
    @State private var records: [CookieRecord] = []
    /// 支付宝 CSV / 微信 XLSX 解析出的统一行（与 Cookie 通路互斥，谁解析成功就清空另一边）
    @State private var externalRows: [ImportService.ExternalBillRow] = []
    @State private var externalNeutral = 0
    @State private var externalSourceName = ""
    @State private var fileName = ""
    @State private var errorMessage: String?
    @State private var summary: ImportSummary?
    @State private var lastReceipt: ImportReceipt? = ImportReceipt.load()
    @State private var defaultAccountId: UUID?
    @State private var isWorking = false
    /// 刚才解析成功、导入完成后要从容器里清掉的那一份
    @State private var pendingInboxFile: URL?
    @State private var inboxFiles: [InboxFile] = []

    /// 从系统分享面板 / 「用其他应用打开」传进来的文件
    private let initialFileURL: URL?
    private let previewSeed: ImportPreviewSeed?

    init(initialFileURL: URL? = nil, showsCloseButton: Bool = false, previewSeed: ImportPreviewSeed? = nil) {
        self.initialFileURL = initialFileURL
        self.showsCloseButton = showsCloseButton
        self.previewSeed = previewSeed
        _externalRows = State(initialValue: previewSeed?.rows ?? [])
        _externalSourceName = State(initialValue: previewSeed?.sourceName ?? "")
        _batches = State(initialValue: previewSeed?.batches ?? ImportBatchStore.load())
        _fileName = State(initialValue: previewSeed?.fileName ?? "")
    }

    private var targetBookId: UUID? {
        BookScope.currentId
            ?? books.first(where: { $0.deletedAt == nil && $0.isDefault })?.id
            ?? books.first(where: { $0.deletedAt == nil })?.id
    }

    private var selectableAccounts: [Account] {
        accounts.filter {
            $0.deletedAt == nil && !$0.isArchived && !$0.isSystem && $0.bookId == targetBookId
        }
    }

    private var previewRecords: [CookieRecord] {
        Array(records.prefix(8))
    }

    private var categoryNames: [String] {
        Array(Set(records.map { $0.primaryCategory })).sorted()
    }

    /// 预览「账单分类 → 本地分类」的映射结果
    private var categoryPreview: [(source: String, target: String)] {
        let existing = ((try? context.fetch(FetchDescriptor<Category>())) ?? []).filter { $0.bookId == targetBookId }
        var seen = Set<String>()
        var result: [(String, String)] = []

        for record in records {
            let name = record.primaryCategory
            guard !seen.contains(name) else { continue }
            seen.insert(name)
            let kind: CategoryKind = record.isIncome ? .income : .expense
            let target = CategoryMatcher.match(name: name, kind: kind, categories: existing)?.name ?? "\(name)（新建）"
            result.append((name, target))
        }
        return Array(result.prefix(8))
    }

    private var expenseCount: Int { externalRows.filter { $0.kind == .expense }.count }
    private var incomeCount: Int { externalRows.filter { $0.kind == .income }.count }
    private var expenseTotal: Int64 { externalRows.filter { $0.kind == .expense }.reduce(0) { $0 + abs($1.amountMinor) } }
    private var incomeTotal: Int64 { externalRows.filter { $0.kind == .income }.reduce(0) { $0 + abs($1.amountMinor) } }

    /// 与库里现有流水比对出的重复标记（逐行，顺序与 externalRows 一致）
    private var duplicateMarks: [ImportDuplicateDetector.RowMark] {
        // 预览种子模式下 allTxns 来自容器，真实走同一套检测逻辑
        ImportDuplicateDetector.analyze(rows: externalRows, existingTxns: Array(allTxns))
    }

    private var duplicateCount: Int { ImportDuplicateDetector.duplicateCount(duplicateMarks) }

    private var importableExternalCount: Int {
        ImportDuplicateDetector.importableCount(rows: externalRows, marks: duplicateMarks)
    }

    private var fieldMappings: [ImportFieldMapping] {
        ImportFieldMappingCatalog.mappings(for: externalSourceName)
    }

    var body: some View {
        content
            .task {
                lastReceipt = ImportReceipt.load()
                if previewSeed == nil {
                    batches = ImportBatchStore.load()
                }
            }
    }

    /// 导入批次历史：默认展开最近 3 批，其余可展开；每批都能单独整批撤销（30 天内回收站可找回）。
    @ViewBuilder
    private var batchSection: some View {
        if !batches.isEmpty {
            Section {
                ForEach(batches) { batch in
                    ImportBatchHistoryRow(
                        batch: batch,
                        message: batchMessages[batch.id],
                        isWorking: isWorking
                    ) {
                        pendingUndoBatch = batch
                    }
                }
            } header: {
                Text("导入记录（30 天内可整批撤销）")
            } footer: {
                Text("每批独立撤销：会把这一批流水移进回收站，30 天内还能恢复。")
            }
            .alert("撤销这批导入？", isPresented: Binding(
                get: { pendingUndoBatch != nil },
                set: { if !$0 { pendingUndoBatch = nil } }
            )) {
                Button("撤销这批", role: .destructive) {
                    if let batch = pendingUndoBatch {
                        pendingUndoBatch = nil
                        undoBatch(batch)
                    }
                }
                Button("取消", role: .cancel) { pendingUndoBatch = nil }
            } message: {
                Text("将把这一批 \(pendingUndoBatch?.count ?? 0) 条流水移入回收站，30 天内可恢复；超过 30 天会永久删除。")
            }
        }
    }

    /// 上次导入的回执条：放进第一屏，方便和银行/支付宝合计对一眼。
    @ViewBuilder
    private var receiptSection: some View {
        if let lastReceipt {
            Section {
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("上次导入")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(lastReceipt.text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var content: some View {
        Form {
            receiptSection
            batchSection

            Section {
                Button {
                    showPicker = true
                } label: {
                    HStack {
                        Image(systemName: "doc.badge.plus")
                        Text(fileName.isEmpty ? "选择 CSV 文件" : fileName)
                        Spacer()
                    }
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(Theme.danger)
                }
            } footer: {
                Text("支持支付宝（CSV）、微信支付（XLSX）、银行流水（复制表格后粘贴）和 Cookie 记账（CSV）。会按付款方式自动建账户、按订单号去重；「不计收支」的提现、还款、充值记成转账，不进消费统计，避免和真实消费重复计数。")
            }

            Section {
                if inboxFiles.isEmpty {
                    Text("「轻账」文件夹里暂时没有 CSV。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(inboxFiles) { file in
                        Button {
                            pendingInboxFile = file.url
                            load(url: file.url)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: file.kind.systemImage)
                                    .font(.system(size: 14))
                                    .foregroundStyle(Theme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Text("\(file.sizeText) · \(file.modifiedText)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowSeparator(.hidden)
                    }
                }
                Button {
                    refreshInbox()
                } label: {
                    Label("刷新列表", systemImage: "arrow.clockwise")
                        .font(.footnote)
                }
                .listRowSeparator(.hidden)
            } header: {
                Text("从「轻账」文件夹读取")
            } footer: {
                Text("把 CSV 放进「文件 App → 我的 iPhone → 轻账 → 导入」，上面就会出现。这条路径不经过系统选择器，不依赖 iCloud 权限。")
            }

            Section {
                Button {
                    importFromClipboard()
                } label: {
                    HStack {
                        Image(systemName: "doc.on.clipboard")
                        Text("从剪贴板粘贴 CSV")
                        Spacer()
                    }
                }
            } footer: {
                Text("如果文件选择器里点不动某个文件（微信/QQ 传来的文件常见），先用文本编辑器打开 CSV、全选复制，再点这里。")
            }

            if !externalRows.isEmpty {
                Section("识别结果") {
                    LabeledContent("来源", value: externalSourceName)
                    LabeledContent("可入账", value: "\(importableExternalCount) 条")
                    LabeledContent("支出", value: "\(expenseCount) 笔 · \(Money.format(expenseTotal))")
                    LabeledContent("收入", value: "\(incomeCount) 笔 · \(Money.format(incomeTotal))")
                    if duplicateCount > 0 {
                        LabeledContent("已存在（将跳过）", value: "\(duplicateCount) 条")
                            .foregroundStyle(Theme.warning)
                    }
                    Text("对一下账单页顶部的「支出合计 / 收入合计」，数字一致就说明没漏。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if externalNeutral > 0 {
                        LabeledContent("不计收支", value: "\(externalNeutral) 条（转账/还款，不导入）")
                    }
                }

                Section("未识别付款方式的记录归入") {
                    Picker("默认账户", selection: $defaultAccountId) {
                        Text("请选择").tag(UUID?.none)
                        ForEach(selectableAccounts, id: \.id) { account in
                            Text(account.name).tag(UUID?.some(account.id))
                        }
                    }
                }

                Section {
                    ImportFieldMappingList(mappings: fieldMappings)
                } header: {
                    Text("字段映射")
                } footer: {
                    Text("账单里的列会按这张表落到轻账字段；认不出的分类先记「其他」。")
                }

                Section {
                    let marks = duplicateMarks
                    ForEach(Array(externalRows.prefix(8).enumerated()), id: \.offset) { index, row in
                        ImportPreviewRow(
                            row: row,
                            duplicateReason: index < marks.count ? marks[index].reason : nil,
                            dateText: dateText(row.occurredAt)
                        )
                    }
                } header: {
                    Text("预览")
                } footer: {
                    Text("暖色底 + 「重复」徽标的行已存在，导入时会跳过；付款方式里的「银行 + 卡种 + 尾号」会自动建成账户，同一张卡两次导入只建一个。")
                }

                Section {
                    Button {
                        runExternalImport()
                    } label: {
                        Text(isWorking ? "导入中…" : (importableExternalCount == 0 ? "没有可导入的新记录" : "导入 \(importableExternalCount) 条记录"))
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                    }
                    .disabled(defaultAccountId == nil || isWorking || importableExternalCount == 0)
                }
            }

            if !records.isEmpty {
                Section("识别结果") {
                    LabeledContent("记录条数", value: "\(records.count)")
                    LabeledContent("支出", value: "\(records.filter { !$0.isIncome }.count) 笔")
                    LabeledContent("收入", value: "\(records.filter { $0.isIncome }.count) 笔")
                    LabeledContent("时间范围", value: "\(dateText(records.map { $0.occurredAt }.min())) ~ \(dateText(records.map { $0.occurredAt }.max()))")
                }

                Section("未指定卡包的记录归入") {
                    Picker("默认账户", selection: $defaultAccountId) {
                        Text("请选择").tag(UUID?.none)
                        ForEach(selectableAccounts, id: \.id) { account in
                            Text(account.name).tag(UUID?.some(account.id))
                        }
                    }
                }

                Section {
                    Text(categoryNames.joined(separator: "、"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("账单里的分类")
                } footer: {
                    Text("导入时会自动落到已有的宽口径分类（例如「咖啡奶茶 → 餐饮」「电费 → 居住」），不会把分类表撑乱。下面是前几条映射预览。")
                }

                if !categoryPreview.isEmpty {
                    Section("归类预览") {
                        ForEach(categoryPreview, id: \.source) { item in
                            HStack(spacing: 6) {
                                Text(item.source)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                                Text(item.target)
                                    .font(.caption)
                                Spacer()
                            }
                        }
                    }
                }

                Section("预览") {
                    ForEach(Array(previewRecords.enumerated()), id: \.offset) { _, record in
                        HStack {
                            Text(record.emoji ?? "📦")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.note ?? record.primaryCategory)
                                    .font(.subheadline)
                                Text("\(dateText(record.occurredAt)) · \(record.primaryCategory)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Money.format(record.amountMinor))
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(record.isIncome ? Theme.income : .primary)
                        }
                    }
                }

                Section {
                    Button {
                        runImport()
                    } label: {
                        Text(isWorking ? "导入中…" : "导入 \(records.count) 条记录")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(defaultAccountId == nil || isWorking)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.pageBackground)
        .navigationTitle("导入账单")
        .navigationBarTitleDisplayMode(.inline)
        .contentMargins(.bottom, Theme.Layout.tabBarHeight + 12, for: .scrollContent)
        .toolbar {
            if initialFileURL != nil || showsCloseButton {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showPicker) {
            DocumentPicker(allowedTypes: [.item]) { url in
                showPicker = false
                load(url: url)
            } onCancel: {
                showPicker = false
            }
        }
        .alert("导入完成", isPresented: Binding(
            get: { summary != nil },
            set: { if !$0 { summary = nil } }
        )) {
            Button("好") {
                records = []
                externalRows = []
                externalNeutral = 0
                fileName = ""
            }
        } message: {
            Text(summary?.description ?? "")
        }
        .onAppear {
            if previewSeed == nil {
                if defaultAccountId == nil {
                    defaultAccountId = selectableAccounts.first?.id
                }
                refreshInbox()
            }
        }
        .task {
            if previewSeed == nil, let url = initialFileURL {
                // 分享进来的副本放在「导入」目录里，导入成功后一并清掉
                pendingInboxFile = url
                load(url: url)
            }
        }
    }

    private func dateText(_ date: Date?) -> String {
        guard let date else { return "—" }
        return DateFormatter.ledgerShort.string(from: date)
    }

    /// 记录这一批新写入的流水 id，供「撤销这次导入」整批软删除。
    private func recordBatch(sourceName: String, before: Set<UUID>) {
        let after = (try? context.fetch(FetchDescriptor<Txn>())) ?? []
        let newTxns = after.filter { !before.contains($0.id) && $0.deletedAt == nil }
        let newIds = newTxns.map(\.id)
        guard !newIds.isEmpty else { return }
        ImportBatchStore.record(ImportBatch(
            sourceName: sourceName,
            txnIds: newIds,
            snapshots: newTxns.map { ImportBatch.TxnSnapshot(txn: $0) }
        ))
        batches = ImportBatchStore.load()
    }

    private func undoBatch(_ batch: ImportBatch) {
        let allAccounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let outcome = ImportBatchStore.undoDetailed(batchId: batch.id, context: context, accounts: allAccounts)
        batches = ImportBatchStore.load()
        if outcome.revoked > 0 {
            let base = "已撤销 \(outcome.revoked) 条，流水已移入回收站，30 天内可恢复。"
            batchMessages[batch.id] = outcome.skippedEdited > 0
                ? base + "另有 \(outcome.skippedEdited) 条已手工编辑，已保留。"
                : base
            Haptics.success()
        } else if outcome.skippedEdited > 0 {
            batchMessages[batch.id] = "这 \(outcome.skippedEdited) 条已手工编辑，未撤回；如需删除请到明细里逐笔处理。"
        } else {
            batchMessages[batch.id] = "这批流水已经不在或已撤销。"
        }
    }

    private func handlePick(_ result: Result<[URL], Error>) {
        errorMessage = nil
        do {
            guard let url = try result.get().first else { return }
            load(url: url)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func refreshInbox() {
        inboxFiles = FileInbox.candidates(kind: .csv)
    }

    private func load(url: URL) {
        errorMessage = nil
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        do {
            let data = try Data(contentsOf: url)
            try ingest(data: data, name: url.lastPathComponent)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// 按扩展名/文件内容分派：.xlsx 走微信，含「支付宝」的 CSV 走支付宝，其余仍按 Cookie 处理。
    private func ingest(data: Data, name: String) throws {
        records = []
        externalRows = []
        externalNeutral = 0
        externalSourceName = ""

        if name.lowercased().hasSuffix(".xlsx") {
            let parsed = try WeChatXLSXImporter.parse(data: data)
            let converted = ImportService.rows(fromWeChat: parsed)
            externalRows = converted.rows
            externalNeutral = converted.skippedNeutral
            externalSourceName = "微信支付 XLSX"
            fileName = name
            if externalRows.isEmpty { errorMessage = "没有解析到任何记录" }
            return
        }

        guard let text = ImportTextDecoder.decode(data) else { throw IngestError.undecodable }

        if text.contains("支付宝") && text.contains("交易时间") {
            let parsed = try AlipayCSVImporter.parse(text: text)
            let converted = ImportService.rows(fromAlipay: parsed)
            externalRows = converted.rows
            externalNeutral = converted.skippedNeutral
            externalSourceName = "支付宝 CSV"
            fileName = name
            if externalRows.isEmpty { errorMessage = "没有解析到任何记录" }
            return
        }

        if BankTableImporter.records(from: text).isEmpty == false {
            let converted = ImportService.rows(fromBankTable: BankTableImporter.records(from: text))
            externalRows = converted.rows
            externalNeutral = converted.skippedNeutral
            externalSourceName = "银行表格"
            fileName = name
            return
        }

        let parsed = try CookieCSVImporter.parse(text: text)
        fileName = name
        records = parsed
        if parsed.isEmpty { errorMessage = "没有解析到任何记录" }
    }

    private enum IngestError: LocalizedError {
        case undecodable
        var errorDescription: String? { "无法识别文件编码" }
    }

    private func importFromClipboard() {
        guard let text = UIPasteboard.general.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "剪贴板里没有文本"
            return
        }
        do {
            if text.contains("支付宝") && text.contains("交易时间") {
                let parsed = try AlipayCSVImporter.parse(text: text)
                let converted = ImportService.rows(fromAlipay: parsed)
                records = []
                externalRows = converted.rows
                externalNeutral = converted.skippedNeutral
                externalSourceName = "支付宝 CSV"
                fileName = "剪贴板内容"
                errorMessage = externalRows.isEmpty ? "没有解析到任何记录" : nil
                return
            }
            let bankRecords = BankTableImporter.records(from: text)
            if !bankRecords.isEmpty {
                let converted = ImportService.rows(fromBankTable: bankRecords)
                records = []
                externalRows = converted.rows
                externalNeutral = converted.skippedNeutral
                externalSourceName = "银行表格"
                fileName = "剪贴板内容"
                errorMessage = nil
                return
            }
            let parsed = try CookieCSVImporter.parse(text: text)
            externalRows = []
            records = parsed
            fileName = "剪贴板内容"
            errorMessage = parsed.isEmpty ? "没有解析到任何记录" : nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func runExternalImport() {
        guard let accountId = defaultAccountId,
              let bookId = targetBookId else {
            errorMessage = "没有可用的当前账本或默认账户"
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let beforeIds = Set(((try? context.fetch(FetchDescriptor<Txn>())) ?? []).map(\.id))
            let result = try ImportService.importExternalRows(
                externalRows,
                skippedNeutral: externalNeutral,
                defaultAccountId: accountId,
                bookId: bookId,
                context: context
            )
            summary = result
            errorMessage = nil
            recordBatch(sourceName: externalSourceName.isEmpty ? "账单导入" : externalSourceName, before: beforeIds)
            saveReceipt(from: externalRows, skippedNeutral: externalNeutral, summary: result)
            if let pendingInboxFile {
                FileInbox.consume(pendingInboxFile)
                self.pendingInboxFile = nil
                refreshInbox()
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Haptics.warning()
        }
    }

    /// 把这次导入的笔数与合计存成回执：关掉预览后，导入页顶部能看到「上次导了多少」。
    private func saveReceipt(
        from rows: [ImportService.ExternalBillRow],
        skippedNeutral: Int,
        summary: ImportSummary
    ) {
        guard !rows.isEmpty else { return }
        var expenseCount = 0
        var expenseMinor: Int64 = 0
        var incomeCount = 0
        var incomeMinor: Int64 = 0
        for row in rows where row.kind != nil {
            if row.kind == .income {
                incomeCount += 1
                incomeMinor += row.amountMinor
            } else {
                expenseCount += 1
                expenseMinor += row.amountMinor
            }
        }
        let receipt = ImportReceipt(
            importedAt: Date(),
            sourceName: externalSourceName.isEmpty ? "账单" : externalSourceName,
            inserted: summary.inserted,
            skippedDuplicate: summary.skippedDuplicate,
            skippedNeutral: skippedNeutral,
            expenseCount: expenseCount,
            expenseMinor: expenseMinor,
            incomeCount: incomeCount,
            incomeMinor: incomeMinor,
            accountsCreated: summary.accountsCreated
        )
        receipt.save()
        lastReceipt = receipt
    }

    private func runImport() {
        guard let accountId = defaultAccountId,
              let bookId = targetBookId else {
            errorMessage = "没有可用的当前账本或默认账户"
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let beforeIds = Set(((try? context.fetch(FetchDescriptor<Txn>())) ?? []).map(\.id))
            let result = try ImportService.importCookie(
                records: records,
                defaultAccountId: accountId,
                bookId: bookId,
                context: context
            )
            summary = result
            errorMessage = nil
            recordBatch(sourceName: "Cookie 记账", before: beforeIds)
            // 容器内的副本已经用过了，删掉，免得下次又出现在列表里
            if let pendingInboxFile {
                FileInbox.consume(pendingInboxFile)
                self.pendingInboxFile = nil
                refreshInbox()
            }
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Haptics.warning()
        }
    }
}
