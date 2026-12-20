import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import UIKit

/// 账单比对：把支付宝/微信导出的 CSV 与本地流水逐条核对。
struct BillCompareView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Txn> { $0.deletedAt == nil }) private var txns: [Txn]
    @Query private var accounts: [Account]
    @Query private var books: [Book]

    @State private var showPicker = false
    @State private var rows: [BillRow] = []
    @State private var result: BillCompareResult?
    @State private var sourceName = ""
    @State private var errorMessage: String?
    @State private var accountId: UUID?
    @State private var toast: String?
    /// 上一次补录的持久结果：toast 1.8 秒就没了，用户会以为「点了没反应」。
    @State private var lastAction: String?
    @State private var inboxFiles: [InboxFile] = []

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

    private var scopedTransactions: [Txn] {
        txns.filter { $0.bookId == targetBookId && $0.accountId == accountId }
    }

    var body: some View {
        Form {
            Section {
                Button {
                    showPicker = true
                } label: {
                    HStack(spacing: Theme.Spacing.m) {
                        LedgerIconTile(symbol: "doc.badge.plus", size: 32, symbolSize: 14)
                        Text(sourceName.isEmpty ? "选择账单 CSV" : sourceName)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                        .font(.callout.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }

                Button {
                    parseClipboard()
                } label: {
                    HStack(spacing: Theme.Spacing.m) {
                        LedgerIconTile(symbol: "doc.on.clipboard", size: 32, symbolSize: 14)
                        Text("从剪贴板读取")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                        .font(.callout.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                Picker("比对账户", selection: $accountId) {
                    Text("请选择").tag(UUID?.none)
                    ForEach(selectableAccounts, id: \.id) { account in
                        Text(account.displayName).tag(UUID?.some(account.id))
                    }
                }
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(Theme.danger)
                }
                if !inboxFiles.isEmpty {
                    ForEach(inboxFiles) { file in
                        Button {
                            handlePick(file.url)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "tablecells")
                                    .foregroundStyle(Theme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name).font(.subheadline).lineLimit(1)
                                    Text("\(file.sizeText) · \(file.modifiedText)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            } footer: {
                Text("支持支付宝、微信导出的账单 CSV。比对结果仅限上方所选账户；比对本身不会改动数据，只有点击“全部补录”才会写入。\n\n选择器里点不动的文件，放进「文件 App → 我的 iPhone → 轻账 → 导入」，会自动出现在上面的列表里。")
            }

            if let lastAction {
                Section {
                    Label(lastAction, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.income)
                } header: {
                    Text("上一次补录")
                }
            }

            if let result {
                Section("比对结果") {
                    row("账单条数", "\(result.totalRows)")
                    row("已对上", "\(result.matchedCount)")
                    row("漏记（账单有、App 没有）", "\(result.missing.count)")
                    row("多记（App 有、账单没有）", "\(result.extra.count)")
                }

                if !result.missing.isEmpty {
                    Section {
                        LabeledContent(
                            "补录到账户",
                            value: selectableAccounts.first(where: { $0.id == accountId })?.displayName ?? "请选择"
                        )
                        Button {
                            fillMissing(result.missing)
                        } label: {
                            Text("全部补录 \(result.missing.count) 条")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(accountId == nil)
                    } header: {
                        Text("漏记明细")
                    } footer: {
                        Text("补录后分类为「其他」，可以在明细里再改。")
                    }

                    if result.missing.count > 30 {
                Text("仅显示前 30 条，共 \(result.missing.count) 条漏记")
                    .font(Theme.Fonts.micro)
                    .foregroundStyle(Theme.textSecondary)
            }
            ForEach(result.missing.prefix(30)) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.counterparty ?? item.subject ?? "未知")
                                    .font(.subheadline)
                                    .lineLimit(1)
                                Text(item.occurredAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(Money.format(item.amountMinor))
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(item.isIncome ? Theme.income : .primary)
                        }
                    }
                }

                if !result.extra.isEmpty {
                    Section {
                        if result.extra.count > 20 {
                Text("仅显示前 20 条，共 \(result.extra.count) 条多记")
                    .font(Theme.Fonts.micro)
                    .foregroundStyle(Theme.textSecondary)
            }
            ForEach(result.extra.prefix(20), id: \.id) { txn in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(txn.note ?? txn.type.displayName)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Text(txn.occurredAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(Money.format(Money.absMinor(txn.amountMinor)))
                                    .font(.subheadline)
                                    .monospacedDigit()
                            }
                        }
                    } header: {
                        Text("多记明细")
                    } footer: {
                        Text("账单里找不到对应记录，可能是手动记的、或金额/日期有偏差。")
                    }
                }

                if result.missing.isEmpty && result.extra.isEmpty {
                    Section {
                        Label("账目完全对上", systemImage: "checkmark.seal")
                            .foregroundStyle(Theme.income)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.pageBackground)
        .navigationTitle("账单比对")
        .navigationBarTitleDisplayMode(.inline)
        .contentMargins(.bottom, Theme.Layout.tabBarHeight + 12, for: .scrollContent)
        .sheet(isPresented: $showPicker) {
            DocumentPicker(allowedTypes: [.item]) { url in
                showPicker = false
                handlePick(url)
            } onCancel: {
                showPicker = false
            }
        }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    .transition(.opacity)
            }
        }
        .onAppear {
            if accountId == nil { accountId = selectableAccounts.first?.id }
            inboxFiles = FileInbox.candidates(kind: .csv)
        }
        .onChange(of: accountId) { _, _ in
            if !rows.isEmpty {
                result = BillMatcher.compare(rows: rows, transactions: scopedTransactions)
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.secondary)
        }
        .font(.subheadline)
    }

    // MARK: - 解析

    private func handlePick(_ url: URL) {
        do {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            // 微信导出的是 XLSX，不是 CSV：直接解析成比对行，用户不必先转格式。
            if url.pathExtension.lowercased() == "xlsx", let rows = xlsxRows(data) {
                sourceName = url.lastPathComponent
                guard accountId != nil else {
                    errorMessage = "请先选择要比对的账户"
                    return
                }
                self.rows = rows
                result = BillMatcher.compare(rows: rows, transactions: scopedTransactions)
                Haptics.success()
                return
            }
            guard let text = decode(data) else {
                errorMessage = "无法识别文件编码"
                return
            }
            sourceName = url.lastPathComponent
            try analyze(text: text)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func parseClipboard() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            errorMessage = "剪贴板里没有文本"
            return
        }
        sourceName = "剪贴板内容"
        do {
            try analyze(text: text)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func analyze(text: String) throws {
        errorMessage = nil
        guard accountId != nil else {
            errorMessage = "请先选择要比对的账户"
            return
        }
        // 银行 App「复制表格」出来的是制表符 + 「摘要/交易金额」列，先按银行流水解析；
        // 支付宝/微信导出的 CSV 仍走原来的列名别名解析。
        if let bankRows = BankTableImporter.billRows(from: text) {
            rows = bankRows
            result = BillMatcher.compare(rows: bankRows, transactions: scopedTransactions)
            Haptics.success()
            return
        }
        let parsed = try BillCSVParser.parse(text: text)
        rows = parsed.rows
        result = BillMatcher.compare(rows: parsed.rows, transactions: scopedTransactions)
        Haptics.success()
    }

    /// 微信 XLSX → 比对行。中性交易（提现、还款）不参与比对，和导入端口径一致。
    private func xlsxRows(_ data: Data) -> [BillRow]? {
        guard let records = try? WeChatXLSXImporter.parse(data: data) else { return nil }
        return records.compactMap { record in
            guard record.direction != .neutral else { return nil }
            return BillRow(
                occurredAt: record.occurredAt,
                amountMinor: abs(record.amountMinor),
                isIncome: record.direction == .income,
                counterparty: record.counterparty.isEmpty ? nil : record.counterparty,
                subject: record.product.isEmpty ? nil : record.product,
                externalId: record.externalId.isEmpty ? nil : record.externalId,
                rawLine: "\(record.occurredAt)|\(record.counterparty)|\(record.amountMinor)",
                isRefund: record.status.contains("退款")
            )
        }
    }

    private func decode(_ data: Data) -> String? {
        ImportTextDecoder.decode(data)
    }

    // MARK: - 补录

    private func fillMissing(_ items: [BillRow]) {
        guard let accountId, let bookId = targetBookId else {
            errorMessage = "还没有选择账户或账本，补录没有执行"
            Haptics.warning()
            return
        }
        do {
            let summary = try ImportService.importBillRows(
                items,
                accountId: accountId,
                bookId: bookId,
                categoryId: nil,
                context: context
            )
            withAnimation {
                toast = summary.message
                lastAction = summary.message
            }
            errorMessage = nil
            Haptics.success()

            // 补录后只在当前账本、当前账户内重新比对。
            let refreshed = ((try? context.fetch(FetchDescriptor<Txn>())) ?? txns)
                .filter { $0.deletedAt == nil && $0.bookId == bookId && $0.accountId == accountId }
            result = BillMatcher.compare(rows: rows, transactions: refreshed)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Haptics.warning()
            return
        }

        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            withAnimation { toast = nil }
        }
    }
}
