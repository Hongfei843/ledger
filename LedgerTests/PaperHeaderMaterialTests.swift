import XCTest

/// M2-A 反馈 11：二级 push 页与表单 sheet 统一纸面实色自绘顶栏守门。
/// 仅做只读源码契约检查，不读取任何真实数据目录，不改动既有测试。
final class PaperHeaderMaterialTests: XCTestCase {

    private let targetViewFiles = [
        "Ledger/Features/Transactions/TxnDetailView.swift",
        "Ledger/Features/Transactions/SearchView.swift",
        "Ledger/Features/Transactions/RefundSheet.swift",
        "Ledger/Features/Today/TrashView.swift",
        "Ledger/Features/Stats/YearOverviewView.swift",
        "Ledger/Features/Stats/MonthlyReportView.swift",
        "Ledger/Features/Stats/CategoryTxnListView.swift",
        "Ledger/Features/Health/DuplicateReviewView.swift",
        "Ledger/Features/Health/DataHealthView.swift",
        "Ledger/Features/Categories/CategorySelectionList.swift",
        "Ledger/Features/Categories/CategoryManageView.swift",
        "Ledger/Features/Budget/BudgetView.swift",
        "Ledger/Features/Accounts/CashFlowPlanView.swift",
        "Ledger/Features/Settings/BillCompareView.swift",
        "Ledger/Features/Settings/BackupRestoreView.swift",
        "Ledger/Features/Settings/BackupPassphraseSheet.swift",
        "Ledger/Features/Settings/ScreenshotGuideView.swift",
        "Ledger/Features/Settings/QuickTemplateManageView.swift",
        "Ledger/Features/Settings/ImportView.swift",
        "Ledger/Features/Settings/ExportView.swift",
        "Ledger/Features/Settings/BookManageView.swift",
        "Ledger/Features/Reimbursement/ClaimReportView.swift",
        "Ledger/Features/Reimbursement/ClaimDetailView.swift",
        "Ledger/Features/Reimbursement/ClaimListView.swift",
        "Ledger/Features/Recurring/RecurringListView.swift"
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

    func testAll25TargetViewsUsePaperHeaderAndHideSystemNavigationBar() {
        XCTAssertEqual(targetViewFiles.count, 25)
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
                occurrenceCount(".toolbar(.hidden, for: .navigationBar)", in: source),
                "每处 LedgerPushHeader 都应有对应的隐藏系统导航栏修饰器：\(path)"
            )
        }
    }

    func testTargetViewsHaveZeroInlineDisplayModeOrNavigationToolbarPlacements() {
        let forbidden = [
            ".navigationBarTitleDisplayMode(.inline)",
            "ToolbarItem(placement: .topBarTrailing)",
            "ToolbarItem(placement: .topBarLeading)",
            "ToolbarItem(placement: .confirmationAction)",
            "ToolbarItem(placement: .cancellationAction)"
        ]
        for path in targetViewFiles {
            let source = readSource(path)
            for token in forbidden {
                XCTAssertFalse(source.contains(token), "\(path) 不得再残留系统导航栏项：\(token)")
            }
        }
    }

    func testTargetViewsHaveZeroNavigationTitleAndToolbarBuilderBlocks() {
        for path in targetViewFiles {
            let source = readSource(path)
            XCTAssertFalse(source.contains(".navigationTitle("), "\(path) 不得再残留 .navigationTitle")
            XCTAssertFalse(source.contains(".toolbar {"), "\(path) 不得再残留导航栏 .toolbar 块")
            XCTAssertFalse(source.contains("toolbarCapsuleLabel("), "\(path) 不得再使用旧工具栏胶囊样式")
        }
    }

    func testQuickTemplatesAndImportAccessibilityAnchorsRemainInSources() {
        let quickTemplates = readSource("Ledger/Features/Settings/QuickTemplateManageView.swift")
        XCTAssertTrue(quickTemplates.contains("quickTemplates.add"))
        let importView = readSource("Ledger/Features/Settings/ImportView.swift")
        XCTAssertTrue(importView.contains("import.chooseFile"))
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

    func testSmokeUITestsUsesStaticTextTitleAnchorsInsteadOfNavigationBars() {
        let source = readSource("LedgerUITests/SmokeUITests.swift")
        XCTAssertFalse(source.isEmpty)
        XCTAssertTrue(source.contains("app.staticTexts[\"常用组合\"]"))
        XCTAssertTrue(source.contains("app.staticTexts[\"导入账单\"]"))
        XCTAssertFalse(source.contains("app.navigationBars[\"常用组合\"]"))
        XCTAssertFalse(source.contains("app.navigationBars[\"导入账单\"]"))
        XCTAssertEqual(occurrenceCount("func " + "test", in: source), 4, "UI smoke 测试必须保持 4 条只增不减")
    }

    func testQuickTemplatesAndImportIdentifiersStayOnInteractiveControls() {
        let quickTemplates = readSource("Ledger/Features/Settings/QuickTemplateManageView.swift")
        XCTAssertTrue(
            quickTemplates.contains(".accessibilityIdentifier(\"quickTemplates.add\")"),
            "quickTemplates.add 必须挂在实际按钮上"
        )
        XCTAssertTrue(
            quickTemplates.contains("LedgerIconButton(systemName: \"plus\", label: \"新建常用组合\")"),
            "常用组合新增入口必须是纸面圆钮且保留 label"
        )

        let importView = readSource("Ledger/Features/Settings/ImportView.swift")
        XCTAssertTrue(importView.contains(".accessibilityIdentifier(\"import.chooseFile\")"))
        XCTAssertTrue(importView.contains("closeIdentifier:"))
        XCTAssertTrue(importView.contains("\"import.close\""))
        XCTAssertTrue(importView.contains(".contentMargins(.bottom, Theme.Layout.tabBarHeight + 12, for: .scrollContent)"))
    }

    func testHeaderModesAndMigratedActionsStayWired() {
        let txnDetail = readSource("Ledger/Features/Transactions/TxnDetailView.swift")
        XCTAssertTrue(txnDetail.contains("LedgerPushHeader(\"记录详情\", mode: headerMode)"))
        XCTAssertTrue(txnDetail.contains("Button(\"编辑\") { showEdit = true }"))

        let search = readSource("Ledger/Features/Transactions/SearchView.swift")
        XCTAssertTrue(search.contains("LedgerPushHeader(\"搜索\", mode: .push)"))
        XCTAssertTrue(search.contains("headerMode: .sheet"))
        XCTAssertTrue(search.contains("TextField(\"备注、商家、分类、账户或金额\""), "隐藏系统导航栏后搜索框必须在内容顶部自绘保留")

        let categorySelection = readSource("Ledger/Features/Categories/CategorySelectionList.swift")
        XCTAssertTrue(categorySelection.contains("var headerMode: LedgerHeaderMode = .push"), "默认 push 返回模式，供 NavigationLink push 使用")

        let passphrase = readSource("Ledger/Features/Settings/BackupPassphraseSheet.swift")
        XCTAssertTrue(passphrase.contains("mode: .sheet"))
        XCTAssertTrue(passphrase.contains("onLeading: { onCancel(); dismiss() }"), "口令面板关闭必须保留原 onCancel 清理动作")
        XCTAssertTrue(passphrase.contains("onSubmit(trimmed)"))

        let claimList = readSource("Ledger/Features/Reimbursement/ClaimListView.swift")
        XCTAssertTrue(claimList.contains("LedgerPushHeader(\"报销\", mode: .push)"))
        XCTAssertTrue(claimList.contains("accessibilityLabel(\"报销报表\")"))
        XCTAssertTrue(claimList.contains("label: \"新建报销单\""))
    }
}
