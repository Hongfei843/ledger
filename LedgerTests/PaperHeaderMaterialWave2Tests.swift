import XCTest

/// M2-A 收尾批次（Wave 2）：剩余 8 个业务视图文件的系统顶栏清零、LedgerPushHeader 接入与业务逻辑保留守门。
/// 仅做只读源码契约检查：不读取 fixtures/real 或实机截图，不改动既有测试。
final class PaperHeaderMaterialWave2Tests: XCTestCase {

    private let targetViewFiles = [
        "Ledger/Features/Accounts/AccountDetailView.swift",
        "Ledger/Features/Accounts/AccountEditView.swift",
        "Ledger/Features/Accounts/AssetOverviewView.swift",
        "Ledger/Features/Loans/LoanListView.swift",
        "Ledger/Features/Loans/LoanDetailView.swift",
        "Ledger/Features/Debts/DebtListView.swift",
        "Ledger/Features/Reconciliation/ReconciliationView.swift",
        "Ledger/Features/Transactions/TransactionListView.swift"
    ]

    private func checkoutRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent() // LedgerTests
        url.deleteLastPathComponent() // checkout root
        return url
    }

    private func readSource(_ relativePath: String) -> String {
        let url = checkoutRoot().appendingPathComponent(relativePath)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    private func occurrenceCount(_ needle: String, in source: String) -> Int {
        source.components(separatedBy: needle).count - 1
    }

    private func swiftFiles(under relative: String) -> [URL] {
        let dir = checkoutRoot().appendingPathComponent(relative)
        guard let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var result: [URL] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            result.append(fileURL)
        }
        return result.sorted { $0.path < $1.path }
    }

    func testAll8TargetViewsUsePaperHeaderAndHideSystemNavigationBar() {
        XCTAssertEqual(targetViewFiles.count, 8)
        let expectedHeaderCounts = [
            "Ledger/Features/Accounts/AccountDetailView.swift": 4,
            "Ledger/Features/Accounts/AccountEditView.swift": 2,
            "Ledger/Features/Accounts/AssetOverviewView.swift": 1,
            "Ledger/Features/Loans/LoanListView.swift": 3,
            "Ledger/Features/Loans/LoanDetailView.swift": 2,
            "Ledger/Features/Debts/DebtListView.swift": 3,
            "Ledger/Features/Reconciliation/ReconciliationView.swift": 1,
            "Ledger/Features/Transactions/TransactionListView.swift": 1
        ]
        for path in targetViewFiles {
            let source = readSource(path)
            XCTAssertFalse(source.isEmpty, "目标文件应存在且非空：\(path)")
            XCTAssertTrue(source.contains("LedgerPushHeader("), "必须使用 LedgerPushHeader：\(path)")
            XCTAssertTrue(
                source.contains(".toolbar(.hidden, for: .navigationBar)"),
                "必须隐藏系统导航栏：\(path)"
            )
            XCTAssertEqual(
                occurrenceCount("LedgerPushHeader(", in: source),
                expectedHeaderCounts[path],
                "LedgerPushHeader 数量应与预期顶栏数一致：\(path)"
            )
        }
    }

    func testTargetViewsHaveZeroNavigationTitleInlineModeOrLegacyToolbar() {
        let forbidden = [
            ".navigationBarTitleDisplayMode(.inline)",
            ".navigationTitle(",
            "ToolbarItem(",
            "ToolbarItem(placement: .topBar",
            "ToolbarItem(placement: .navigationBar",
            ".confirmationAction",
            ".cancellationAction",
            ".toolbar {",
            "toolbarCapsuleLabel("
        ]
        for path in targetViewFiles {
            let source = readSource(path)
            for token in forbidden {
                XCTAssertFalse(source.contains(token), "\(path) 不得残留系统导航栏/旧工具栏写法：\(token)")
            }
        }
    }

    func testTargetViewsContainZeroForbiddenDesignSubstringsOrNumericCornerRadius() {
        let forbidden = [".shadow(", "glassEffect", "SectorMark", ".fileImporter("]
        for path in targetViewFiles {
            let source = readSource(path)
            for token in forbidden {
                XCTAssertFalse(source.contains(token), "\(path) 不得包含禁用子串 \(token)")
            }
            let chunks = source.components(separatedBy: "cornerRadius(").dropFirst()
            for chunk in chunks {
                let trimmed = chunk.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
                XCTAssertNotEqual(trimmed.first?.isNumber, true, "\(path) 不得写数字字面量 cornerRadius")
            }
        }
    }

    func testBankPickerSearchableReplacedByInlinePaperSearchRow() {
        for path in targetViewFiles {
            XCTAssertFalse(readSource(path).contains(".searchable("), "\(path) 不得再依赖隐藏导航栏上的 .searchable")
        }
        let source = readSource("Ledger/Features/Accounts/AccountEditView.swift")
        XCTAssertTrue(source.contains("struct BankPickerView: View"))
        XCTAssertTrue(source.contains("LedgerPushHeader(\"选择\", mode: .sheet)"))
        XCTAssertTrue(source.contains("TextField(\"搜索银行或平台\", text: $keyword)"))
        XCTAssertTrue(source.contains("Image(systemName: \"magnifyingglass\")"))
        XCTAssertTrue(source.contains("Image(systemName: \"xmark.circle.fill\")"))
        XCTAssertTrue(source.contains("keyword = \"\""))
        XCTAssertTrue(source.contains("cornerRadius: Theme.Radius.button"))
        XCTAssertEqual(occurrenceCount("NavigationStack {", in: source), 2, "AccountEditView 与 BankPickerView 各自的 sheet NavigationStack 保留")
        XCTAssertTrue(source.contains(".sheet(isPresented: $showBankPicker)"))
    }

    func testAccountDetailAndAccountEditBusinessLogicPreserved() {
        let detail = readSource("Ledger/Features/Accounts/AccountDetailView.swift")
        XCTAssertTrue(detail.contains("LedgerPushHeader(account.name, mode: .push)"))
        XCTAssertTrue(detail.contains("Button(\"编辑\") { showEdit = true }"))
        XCTAssertTrue(detail.contains("Button(\"账单设置\") { showCreditEditor = true }"))
        XCTAssertTrue(detail.contains("LedgerPushHeader(\"账单设置\", mode: .sheet)"))
        XCTAssertTrue(detail.contains("LedgerPushHeader(\"登记本期账单\", mode: .sheet)"))
        XCTAssertTrue(detail.contains("LedgerPushHeader(\"记还款\", mode: .sheet)"))
        XCTAssertTrue(detail.contains("account.type != .receivable && account.type != .payable"))
        XCTAssertTrue(detail.contains("guard account.type != .receivable && account.type != .payable else { return }"))
        XCTAssertTrue(detail.contains("往来台账账户"))
        XCTAssertTrue(detail.contains("StatementSettlementService.rebuild("))
        XCTAssertEqual(occurrenceCount(".sheet(", in: detail), 4, "账户详情原有 4 个 .sheet 一个不能丢")
        XCTAssertEqual(occurrenceCount(".presentationDetents([.medium])", in: detail), 3, "3 个账单/还款 sheet 的 medium detent 保留")

        let edit = readSource("Ledger/Features/Accounts/AccountEditView.swift")
        XCTAssertTrue(edit.contains("LedgerPushHeader(isEditing ? \"编辑账户\" : \"新建账户\", mode: .sheet)"))
        XCTAssertTrue(edit.contains("AccountType.allCases.filter { $0 != .loan && $0 != .receivable && $0 != .payable }"))
        XCTAssertTrue(edit.contains("isProtectedSystemAccount"))
        XCTAssertTrue(edit.contains("account.type == .receivable || account.type == .payable"))
        XCTAssertTrue(edit.contains(".confirmationDialog(\"归档账户\""))
        XCTAssertTrue(edit.contains(".confirmationDialog(\"删除后历史流水仍保留，确定？\""))
        XCTAssertTrue(edit.contains(".onAppear(perform: load)"))
        XCTAssertTrue(edit.contains("UndoCenter.shared.offer"))
        XCTAssertTrue(edit.contains(".ledgerHeaderCapsule(enabled: !name.trimmingCharacters(in: .whitespaces).isEmpty)"))
        XCTAssertTrue(edit.contains(".disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)"))
    }

    func testAssetOverviewAndReconciliationBusinessLogicPreserved() {
        let overview = readSource("Ledger/Features/Accounts/AssetOverviewView.swift")
        XCTAssertTrue(overview.contains("LedgerPushHeader(\"资产总览\", mode: .push)"))
        XCTAssertTrue(overview.contains(".filter { (balances[$0.id] ?? 0) >= 0 }"))
        XCTAssertTrue(overview.contains(".filter { (balances[$0.id] ?? 0) < 0 }"))
        XCTAssertTrue(overview.contains("BalanceService.totals(accounts: accounts, transactions: txns, bookId: nil)"))
        XCTAssertTrue(overview.contains(".task(id: overviewTaskID)"))
        XCTAssertTrue(overview.contains(".ledgerTabBarClearance()"))
        XCTAssertTrue(overview.contains("含现金储蓄、投资、借出应收及信用卡溢缴等正余额账户，明细加总等于总资产。"))
        XCTAssertTrue(overview.contains("含信用卡欠款、贷款负债与借入应付等负余额账户，明细加总等于总负债。"))

        let recon = readSource("Ledger/Features/Reconciliation/ReconciliationView.swift")
        XCTAssertTrue(recon.contains("LedgerPushHeader(\"对账\", mode: .push)"))
        XCTAssertTrue(recon.contains("$0.type != .receivable && $0.type != .payable"))
        XCTAssertTrue(recon.contains("applyAll()"))
        XCTAssertTrue(recon.contains("undoReconciliation()"))
        XCTAssertTrue(recon.contains(".safeAreaInset(edge: .bottom)"))
        XCTAssertTrue(recon.contains(".onDisappear { undoTimer?.cancel() }"))
        XCTAssertTrue(recon.contains(".ledgerTabBarClearance()"))
    }

    func testLoanListAndLoanDetailBusinessLogicPreserved() {
        let list = readSource("Ledger/Features/Loans/LoanListView.swift")
        XCTAssertTrue(list.contains("LedgerPushHeader(\"负债\", mode: .push)"))
        XCTAssertTrue(list.contains("LedgerIconButton(systemName: \"plus\", label: \"新建贷款\")"))
        XCTAssertTrue(list.contains("LedgerPushHeader(\"新建贷款\", mode: .sheet)"))
        XCTAssertTrue(list.contains("LedgerPushHeader(\"编辑贷款\", mode: .sheet)"))
        XCTAssertTrue(list.contains("Picker(\"放款到账\", selection: $disbursementAccountId)"))
        XCTAssertTrue(list.contains("不记放款到账（直接形成负债）"))
        XCTAssertTrue(list.contains("let disbursement = Txn("))
        XCTAssertTrue(list.contains("disbursementAccountId"))
        XCTAssertTrue(list.contains("previewItems"))
        XCTAssertTrue(list.contains(".disabled(!canSave)"))
        XCTAssertTrue(list.contains(".presentationDetents([.large])"))
        XCTAssertTrue(list.contains(".presentationDetents([.medium, .large])"))
        XCTAssertTrue(list.contains(".onAppear {"))
        XCTAssertTrue(list.contains(".hidesLedgerTabBarOnPush()"))

        let detail = readSource("Ledger/Features/Loans/LoanDetailView.swift")
        XCTAssertTrue(detail.contains("LedgerPushHeader(loan.name, mode: .push)"))
        XCTAssertTrue(detail.contains("LedgerPushHeader(\"提前还款\", mode: .sheet, onLeading: { showPrepay = false })"))
        XCTAssertTrue(detail.contains("按计划校准贷款余额"))
        XCTAssertTrue(detail.contains("资产负债表入账"))
        XCTAssertTrue(detail.contains("calibrateLiabilityBalance()"))
        XCTAssertTrue(detail.contains("prepayPreview"))
        XCTAssertTrue(detail.contains(".sheet(isPresented: $showPrepay)"))
        XCTAssertTrue(detail.contains(".alert(\"暂时无法记账\""))
        XCTAssertTrue(detail.contains(".ledgerTabBarClearance()"))
    }

    func testDebtListSettlementAndEditBusinessLogicPreserved() {
        let debt = readSource("Ledger/Features/Debts/DebtListView.swift")
        XCTAssertTrue(debt.contains("LedgerPushHeader(\"借入借出\", mode: .push)"))
        XCTAssertTrue(debt.contains("LedgerIconButton(systemName: \"plus\", label: \"记一笔借入借出\")"))
        XCTAssertTrue(debt.contains("DebtLedger.reconcileAll(context: context)"))
        XCTAssertTrue(debt.contains("DebtLedger.softDeleteDebt"))
        XCTAssertTrue(debt.contains("settlementDraft"))
        XCTAssertTrue(debt.contains("DebtLedger.summary(debts: live, accounts: accounts, transactions: allTxns)"))
        XCTAssertTrue(debt.contains("DebtLedger.outstandingMinor"))
        XCTAssertTrue(debt.contains("UndoCenter.shared.offer"))
        XCTAssertTrue(debt.contains(".ledgerTabBarClearance()"))
        XCTAssertEqual(occurrenceCount(".confirmationDialog(", in: debt), 1, "磁盘上原有的删除确认 .confirmationDialog 保留")
        XCTAssertEqual(occurrenceCount(".sheet(", in: debt), 3, "showAdd / editing / settlementDraft 三个 .sheet 保留")
        XCTAssertTrue(debt.contains(".sheet(isPresented: $showAdd)"))
        XCTAssertTrue(debt.contains(".sheet(item: $editing)"))
        XCTAssertTrue(debt.contains(".sheet(item: $settlementDraft)"))
        XCTAssertTrue(debt.contains(".task {"))
        XCTAssertTrue(debt.contains("DebtLedger.reconcileAll(context: context)"))

        XCTAssertTrue(debt.contains("LedgerPushHeader(navigationTitle, mode: .sheet)"))
        XCTAssertTrue(debt.contains("Button(partialMode ? (debt.direction == .lend ? \"确认收回\" : \"确认归还\") : \"确认结清\") { confirm() }"))
        XCTAssertTrue(debt.contains(".ledgerHeaderCapsule(enabled: canConfirm)"))
        XCTAssertTrue(debt.contains(".disabled(!canConfirm)"))
        XCTAssertTrue(debt.contains("private var navigationTitle: String"))

        XCTAssertTrue(debt.contains("LedgerPushHeader(debt == nil ? \"记一笔借贷\" : \"编辑借贷\", mode: .sheet)"))
        XCTAssertTrue(debt.contains("Toggle(\"记资金往来（严格计入账户余额）\", isOn: $linkFunding)"))
        XCTAssertTrue(debt.contains("locksDirectionAndAmount"))
        XCTAssertTrue(debt.contains(".ledgerHeaderCapsule(enabled: canSave)"))
        XCTAssertTrue(debt.contains(".onAppear(perform: load)"))
    }

    func testTransactionListCustomRangeSheetAndDetentScopedChanges() {
        let source = readSource("Ledger/Features/Transactions/TransactionListView.swift")
        XCTAssertTrue(source.contains(".presentationDetents([.height(360)])"))
        XCTAssertFalse(source.contains(".height(300)"))
        XCTAssertTrue(source.contains("LedgerPushHeader(\"自定义区间\", mode: .sheet, onLeading: { showCustomRange = false })"))
        XCTAssertTrue(source.contains("Button(\"确定\")"))
        XCTAssertTrue(source.contains(".ledgerHeaderCapsule(enabled: true)"))
        XCTAssertTrue(source.contains("kind: .custom"))
        XCTAssertTrue(source.contains("customStart: customStart"))
        XCTAssertTrue(source.contains("customEnd: customEnd"))
        XCTAssertTrue(source.contains("DatePicker(\"开始\", selection: $customStart, displayedComponents: .date)"))
        XCTAssertTrue(source.contains("DatePicker(\"结束\", selection: $customEnd, in: customStart..., displayedComponents: .date)"))

        // 主页面自绘顶栏与原有业务修饰器不动
        XCTAssertTrue(source.contains("showsBackButton"))
        XCTAssertTrue(source.contains("private func topBar() -> some View"))
        XCTAssertTrue(source.contains("BalanceService.totals("))
        XCTAssertTrue(source.contains(".task(id: snapshotKey)"))
        XCTAssertTrue(source.contains(".fullScreenCover(isPresented: $showEntry)"))
        XCTAssertTrue(source.contains(".fullScreenCover(item: $editingTxn)"))
        XCTAssertTrue(source.contains(".navigationDestination(isPresented: $showSearch)"))
        XCTAssertTrue(source.contains(".onChange(of: period)"))
        XCTAssertTrue(source.contains(".onChange(of: undoCenter.pending)"))
    }

    func testAppWideInlineNavigationModeZeroAndSettingsHiddenBarAndSmokeCount() {
        var scannedCount = 0
        for dir in ["Ledger/Features", "Ledger/Core"] {
            for fileURL in swiftFiles(under: dir) {
                scannedCount += 1
                let source = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
                for rawLine in source.components(separatedBy: .newlines) {
                    let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("//") { continue } // 同时覆盖 // 与 /// 注释行
                    XCTAssertFalse(
                        rawLine.contains(".navigationBarTitleDisplayMode(.inline)"),
                        "App 源码非注释行不得再调用 .navigationBarTitleDisplayMode(.inline)：\(fileURL.lastPathComponent)"
                    )
                }
            }
        }
        XCTAssertGreaterThan(scannedCount, 80, "应扫描到完整 Features 与 Core Swift 源码树")

        let settings = readSource("Ledger/Features/Settings/SettingsView.swift")
        XCTAssertTrue(settings.contains(".toolbar(.hidden, for: .navigationBar)"))

        let smoke = readSource("LedgerUITests/SmokeUITests.swift")
        XCTAssertEqual(occurrenceCount("func " + "test", in: smoke), 4, "SmokeUITests 必须保持 4 条测试只增不减")
    }
}
