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
    @State private var latestBatch: ImportBatch? = ImportBatchStore.latest()
    @State private var batchMessage: String?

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

    init(initialFileURL: URL? = nil, showsCloseButton: Bool = false) {
        self.initialFileURL = initialFileURL
        self.showsCloseButton = showsCloseButton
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

    var body: some View {
        content
            .task {
                lastReceipt = ImportReceipt.load()
                latestBatch = ImportBatchStore.latest()
            }
    }

    /// 最近一次导入的回执 + 整批撤销（30 天内可在回收站找回）
    @ViewBuilder
    private var batchSection: some View {
        if let batch = latestBatch {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(batch.sourceName) · \(BrainCardEngine.dayText(batch.createdAt)) · \(batch.count) 条")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button(role: .destructive) {
                        undoLatestBatch()
                    } label: {
                        Text("撤销这次导入（\(batch.count) 条）")
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                    }
                    if let batchMessage {
                        Text(batchMessage)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            } header: {
                Text("最近一次导入")
            } footer: {
                Text("撤销会把这一批流水移进回收站，30 天内还能恢复。")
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
                    LabeledContent("可入账", value: "\(externalRows.filter { $0.kind != nil }.count) 条")
                    LabeledContent("支出", value: "\(expenseCount) 笔 · \(Money.format(expenseTotal))")
                    LabeledContent("收入", value: "\(incomeCount) 笔 · \(Money.format(incomeTotal))")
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
                    ForEach(Array(externalRows.prefix(8).enumerated()), id: \.offset) { _, row in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.payee ?? row.categoryHint)
                                    .font(.subheadline)
                                Text("\(dateText(row.occurredAt)) · \(row.categoryHint)\(row.accountRaw.map { " · \($0)" } ?? "")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(row.kind == nil ? "不计" : Money.format(row.amountMinor))
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(row.kind == .income ? Theme.income : (row.kind == nil ? .secondary : .primary))
                        }
                    }
                } header: {
                    Text("预览")
                } footer: {
                    Text("付款方式里的「银行 + 卡种 + 尾号」会自动建成账户，同一张卡两次导入只建一个；账单分类按内置 22 类映射，认不出的先记「其他」。")
                }

                Section {
                    Button {
                        runExternalImport()
                    } label: {
                        Text(isWorking ? "导入中…" : "导入 \(externalRows.filter { $0.kind != nil }.count) 条记录")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(defaultAccountId == nil || isWorking)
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
                                    .font(.system(size: 9))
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
            if defaultAccountId == nil {
                defaultAccountId = selectableAccounts.first?.id
            }
            refreshInbox()
        }
        .task {
            if let url = initialFileURL {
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
        let newIds = after.filter { !before.contains($0.id) && $0.deletedAt == nil }.map(\.id)
        guard !newIds.isEmpty else { return }
        ImportBatchStore.record(ImportBatch(sourceName: sourceName, txnIds: newIds))
        latestBatch = ImportBatchStore.latest()
        batchMessage = nil
    }

    private func undoLatestBatch() {
        guard let batch = latestBatch else { return }
        let allAccounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let count = ImportBatchStore.undo(batchId: batch.id, context: context, accounts: allAccounts)
        latestBatch = ImportBatchStore.latest()
        if count > 0 {
            batchMessage = "已撤销 \(count) 条，流水已移入回收站，30 天内可恢复。"
            Haptics.success()
        } else {
            batchMessage = "这批流水已经不在或已撤销。"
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
