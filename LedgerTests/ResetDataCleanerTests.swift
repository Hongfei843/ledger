import XCTest
import Foundation
@testable import Ledger

/// 初始化数据非模型缓存清理（M2-A 反馈 2：点初始化后仍看得到导入账单记录）的单测。
/// 全部测试使用独立 `UserDefaults` suite 并在 tearDown / defer 中移除 domain，绝不写模拟器 `.standard`。
final class ResetDataCleanerTests: XCTestCase {
    private var createdSuiteNames: [String] = []
    private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    override func tearDown() {
        for name in createdSuiteNames {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        createdSuiteNames.removeAll()
        super.tearDown()
    }

    private func makeDefaults() -> (suiteName: String, defaults: UserDefaults) {
        let suiteName = "ResetDataCleanerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        createdSuiteNames.append(suiteName)
        return (suiteName, defaults)
    }

    private func makeSampleBatch() -> ImportBatch {
        ImportBatch(createdAt: fixedNow, sourceName: "测试账单样本", txnIds: [UUID(), UUID()])
    }

    private func makeSampleReceipt() -> ImportReceipt {
        ImportReceipt(
            importedAt: fixedNow,
            sourceName: "测试账单样本",
            inserted: 2,
            skippedDuplicate: 1,
            skippedNeutral: 0,
            expenseCount: 2,
            expenseMinor: 100,
            incomeCount: 0,
            incomeMinor: 0,
            accountsCreated: 1
        )
    }

    // MARK: - 1. 核心回归：导入批次与导入回执被清除

    func testCleanupRemovesImportBatchesAndReceiptFromDefaults() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ImportBatchStore.save([makeSampleBatch()], defaults: defaults)
        XCTAssertEqual(ImportBatchStore.load(defaults: defaults, now: fixedNow).count, 1)

        let receiptData = try JSONEncoder().encode(makeSampleReceipt())
        defaults.set(receiptData, forKey: "import.lastReceipt")
        XCTAssertNotNil(defaults.data(forKey: "import.lastReceipt"))

        ResetDataCleaner.applyNonModelCleanup(defaults: defaults)

        XCTAssertTrue(ImportBatchStore.load(defaults: defaults, now: fixedNow).isEmpty, "清库后不能再看到旧的导入批次卡")
        XCTAssertNil(defaults.data(forKey: ImportBatchStore.storageKey))
        XCTAssertNil(defaults.data(forKey: "import.lastReceipt"), "清库后不能残留上次导入回执")
        XCTAssertNil(
            defaults.data(forKey: "import.lastReceipt").flatMap {
                try? JSONDecoder().decode(ImportReceipt.self, from: $0)
            }
        )
    }

    // MARK: - 2. 上次账户/分类记忆、重复忽略、卡片忽略

    func testCleanupRemovesLastAccountCategoryAndIgnoreState() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let staleAccountId = UUID()
        let staleCategoryId = UUID()
        defaults.set(staleAccountId.uuidString, forKey: "capture.lastAccountId")
        defaults.set(staleCategoryId.uuidString, forKey: "capture.lastCategoryId")
        defaults.set(staleAccountId.uuidString, forKey: "entry.lastAccountId")
        defaults.set(staleCategoryId.uuidString, forKey: "entry.lastCategoryId")

        defaults.set(
            DuplicateIgnoreStore.raw(from: ["group-a", "group-b"]),
            forKey: "health.ignoredDuplicates"
        )
        BrainCardIgnoreStore.ignore("due:sample", days: 7, defaults: defaults, now: fixedNow)

        // 清理前确认都已写入独立 suite
        XCTAssertEqual(defaults.string(forKey: "capture.lastAccountId"), staleAccountId.uuidString)
        XCTAssertEqual(defaults.string(forKey: "entry.lastCategoryId"), staleCategoryId.uuidString)
        XCTAssertFalse(DuplicateIgnoreStore.keys(from: defaults.string(forKey: "health.ignoredDuplicates") ?? "").isEmpty)
        XCTAssertFalse(BrainCardIgnoreStore.ignoredKeys(defaults: defaults, now: fixedNow).isEmpty)

        ResetDataCleaner.applyNonModelCleanup(defaults: defaults)

        for key in [
            "capture.lastAccountId", "capture.lastCategoryId",
            "entry.lastAccountId", "entry.lastCategoryId",
            "health.ignoredDuplicates", "brain.ignoredCards"
        ] {
            XCTAssertNil(defaults.object(forKey: key), "预期清除 \(key)")
        }
        XCTAssertTrue(BrainCardIgnoreStore.ignoredKeys(defaults: defaults, now: fixedNow).isEmpty)
        // 顺带校验静态常量与字面量一致，防未来改常量名不同步
        XCTAssertEqual(CaptureDefaults.lastAccountKey, "capture.lastAccountId")
        XCTAssertEqual(CaptureDefaults.lastCategoryKey, "capture.lastCategoryId")
        XCTAssertEqual(BrainCardIgnoreStore.storageKey, "brain.ignoredCards")
    }

    // MARK: - 3. 搜索历史、草稿、撤销回执、幂等、提案、报销提醒与其它业务缓存

    func testCleanupRemovesSearchDraftsAndOtherBusinessCaches() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        SearchHistory.record("示例搜索词", defaults: defaults)
        XCTAssertEqual(SearchHistory.load(defaults: defaults), ["示例搜索词"])

        defaults.set(Data([0x01, 0x02]), forKey: CaptureDraftStore.storageKey)
        let undoReceipt = AutoCommitReceipt(txnId: UUID(), message: "测试撤销回执", createdAt: fixedNow)
        CaptureDraftStore.saveAutoCommit(undoReceipt, defaults: defaults)
        XCTAssertTrue(CaptureIdempotency.shouldAccept("token-a", defaults: defaults, now: fixedNow))
        defaults.set(Data([0x03]), forKey: MerchantRuleProposalStore.storageKey)
        defaults.set(Data([0x04]), forKey: ScreenshotImportStore.storageKey)

        let claimId = UUID()
        XCTAssertNotNil(ClaimReminderStore.toggle(claimId: claimId, now: fixedNow, defaults: defaults))
        XCTAssertFalse(ClaimReminderStore.fireDates(defaults: defaults).isEmpty)

        defaults.set(UUID().uuidString, forKey: "book.currentId")
        defaults.set(3, forKey: "seed.categories.version")
        defaults.set(true, forKey: "onboarding.completed")
        defaults.set("entry", forKey: "intent.pendingAction")
        defaults.set("shortcut.sample", forKey: "quick.pendingAction")
        defaults.set("file:///tmp/sample.csv", forKey: "files.pendingURL")

        // 补齐 nonModelKeysToClear 的其余 key，确保本测试对清理清单 21 个 key 做全覆盖播种与验证
        ImportBatchStore.save([makeSampleBatch()], defaults: defaults)
        defaults.set(try JSONEncoder().encode(makeSampleReceipt()), forKey: "import.lastReceipt")
        defaults.set(UUID().uuidString, forKey: "capture.lastAccountId")
        defaults.set(UUID().uuidString, forKey: "capture.lastCategoryId")
        defaults.set(UUID().uuidString, forKey: "entry.lastAccountId")
        defaults.set(UUID().uuidString, forKey: "entry.lastCategoryId")
        defaults.set("group-x", forKey: "health.ignoredDuplicates")
        BrainCardIgnoreStore.ignore("anomaly:sample", days: 7, defaults: defaults, now: fixedNow)

        // 清理前所有业务 key 均非空
        for key in ResetDataCleaner.nonModelKeysToClear {
            XCTAssertNotNil(defaults.object(forKey: key), "测试准备阶段应写入 \(key)")
        }

        ResetDataCleaner.applyNonModelCleanup(defaults: defaults)

        for key in ResetDataCleaner.nonModelKeysToClear {
            XCTAssertNil(defaults.object(forKey: key), "清理后 \(key) 必须被移除")
        }
        XCTAssertTrue(SearchHistory.load(defaults: defaults).isEmpty)
        XCTAssertTrue(ClaimReminderStore.fireDates(defaults: defaults).isEmpty)
        XCTAssertNil(CaptureDraftStore.takeAutoCommit(defaults: defaults, now: fixedNow))
        XCTAssertEqual(SearchHistory.storageKey, "search.recentKeywords")
        XCTAssertEqual(CaptureDraftStore.autoCommitKey, "capture.lastAutoCommit")
        XCTAssertEqual(ClaimReminderStore.key, "ui.claimReminders.v1")
        XCTAssertEqual(BookScope.key, "book.currentId")
    }

    // MARK: - 4. 外观、安全与用户配置保留（红线）

    func testCleanupPreservesAppearanceSecurityAndPersonalPreferences() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 同时放一些业务垃圾，确保清理确实执行了，而不是空跑
        ImportBatchStore.save([makeSampleBatch()], defaults: defaults)

        defaults.set("warmLatte", forKey: "ui.skinID")
        defaults.set("7A5C3E", forKey: "ui.accentHex")
        defaults.set("emoji", forKey: "ui.iconStyle")
        defaults.set(false, forKey: "feedback.hapticsEnabled")
        defaults.set(true, forKey: "security.lockEnabled")
        defaults.set(false, forKey: "ui.reminders.enabled")
        defaults.set(true, forKey: "entry.keepGoingAfterSave")
        defaults.set("personal", forKey: "stats.lastCaliber")
        defaults.set(Data([0x09, 0x08]), forKey: "home.periodPreference")
        defaults.set(1_700_000_000.0, forKey: "backup.lastExportAt")
        defaults.set(1_700_000_100.0, forKey: "backup.lastRestoreAt")

        let saved = SavedSearch(
            name: "我的样本筛选",
            keyword: "样本词",
            types: [],
            accountId: nil,
            categoryId: nil,
            onlyReimbursable: false,
            onlyRefunds: false,
            minAmountMinor: nil,
            maxAmountMinor: nil,
            dateScope: "all"
        )
        defaults.set(try JSONEncoder().encode([saved]), forKey: "search.saved")

        ResetDataCleaner.applyNonModelCleanup(defaults: defaults)

        XCTAssertTrue(ImportBatchStore.load(defaults: defaults, now: fixedNow).isEmpty)
        XCTAssertEqual(defaults.string(forKey: "ui.skinID"), "warmLatte")
        XCTAssertEqual(defaults.string(forKey: "ui.accentHex"), "7A5C3E")
        XCTAssertEqual(defaults.string(forKey: "ui.iconStyle"), "emoji")
        XCTAssertEqual(defaults.object(forKey: "feedback.hapticsEnabled") as? Bool, false)
        XCTAssertTrue(defaults.bool(forKey: "security.lockEnabled"), "面容/密码锁开关绝不能被清掉")
        XCTAssertEqual(defaults.object(forKey: "ui.reminders.enabled") as? Bool, false)
        XCTAssertEqual(defaults.object(forKey: "entry.keepGoingAfterSave") as? Bool, true)
        XCTAssertEqual(defaults.string(forKey: "stats.lastCaliber"), "personal")
        XCTAssertEqual(defaults.data(forKey: "home.periodPreference"), Data([0x09, 0x08]))
        XCTAssertEqual(defaults.double(forKey: "backup.lastExportAt"), 1_700_000_000.0, accuracy: 0.0001)
        XCTAssertEqual(defaults.double(forKey: "backup.lastRestoreAt"), 1_700_000_100.0, accuracy: 0.0001)

        let decodedSaved = defaults.data(forKey: "search.saved")
            .flatMap { try? JSONDecoder().decode([SavedSearch].self, from: $0) }
        XCTAssertEqual(decodedSaved, [saved], "用户主动保存的搜索条件必须原样保留")

        // 常量一致性
        XCTAssertEqual(Theme.skinIDKey, "ui.skinID")
        XCTAssertEqual(Theme.accentHexKey, "ui.accentHex")
        XCTAssertEqual(CategoryIcon.styleKey, "ui.iconStyle")
        XCTAssertEqual(Haptics.enabledKey, "feedback.hapticsEnabled")
        XCTAssertEqual(NotificationService.enabledKey, "ui.reminders.enabled")
        XCTAssertEqual(PeriodPreference.storageKey, "home.periodPreference")
        for key in [
            "ui.skinID", "ui.accentHex", "ui.iconStyle", "feedback.hapticsEnabled",
            "security.lockEnabled", "ui.reminders.enabled", "entry.keepGoingAfterSave",
            "home.periodPreference", "stats.lastCaliber", "search.saved",
            "backup.lastExportAt", "backup.lastRestoreAt"
        ] {
            XCTAssertTrue(ResetDataCleaner.preservedPreferenceKeys.contains(key), "保留清单应包含 \(key)")
        }
    }

    // MARK: - 5. 幂等性

    func testCleanupIsIdempotentWhenCalledRepeatedly() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 空 suite 上连续调两次也不报错
        ResetDataCleaner.applyNonModelCleanup(defaults: defaults)
        ResetDataCleaner.applyNonModelCleanup(defaults: defaults)
        XCTAssertNil(defaults.data(forKey: ImportBatchStore.storageKey))

        // 有数据 + 有保留项时连续调用两次结果完全一致
        ImportBatchStore.save([makeSampleBatch()], defaults: defaults)
        defaults.set(Data("receipt".utf8), forKey: "import.lastReceipt")
        defaults.set("health.value", forKey: "health.ignoredDuplicates")
        defaults.set("warmLatte", forKey: "ui.skinID")
        defaults.set(true, forKey: "security.lockEnabled")
        defaults.set("entry", forKey: "intent.pendingAction")

        ResetDataCleaner.applyNonModelCleanup(defaults: defaults)
        let firstSnapshot = defaults.dictionaryRepresentation() as NSDictionary
        ResetDataCleaner.applyNonModelCleanup(defaults: defaults)
        let secondSnapshot = defaults.dictionaryRepresentation() as NSDictionary

        XCTAssertEqual(secondSnapshot, firstSnapshot)
        XCTAssertEqual(defaults.string(forKey: "ui.skinID"), "warmLatte")
        XCTAssertTrue(defaults.bool(forKey: "security.lockEnabled"))
    }

    // MARK: - 6. 清单不变量：无重复、零交集、常量对齐

    func testKeyListsHaveNoDuplicatesAndNoOverlapAndMatchConstants() {
        let clearList = ResetDataCleaner.nonModelKeysToClear
        let preservedList = ResetDataCleaner.preservedPreferenceKeys
        let clearSet = Set(clearList)
        let preservedSet = Set(preservedList)

        XCTAssertEqual(clearSet.count, clearList.count, "nonModelKeysToClear 不允许有重复 key")
        XCTAssertEqual(preservedSet.count, preservedList.count, "preservedPreferenceKeys 不允许有重复 key")
        XCTAssertTrue(clearSet.intersection(preservedSet).isEmpty, "清理清单与保留清单交集必须为空")

        for key in clearList {
            XCTAssertTrue(ResetDataCleaner.shouldClear(key: key), "\(key) 在清理集合中，shouldClear 必须为 true")
            XCTAssertFalse(
                ResetDataCleaner.preservedKeyPrefixes.contains(where: { key.hasPrefix($0) }),
                "\(key) 不得命中保留前缀，否则 applyNonModelCleanup 删不掉它"
            )
        }
        for key in preservedList {
            XCTAssertFalse(ResetDataCleaner.shouldClear(key: key), "\(key) 在保留集合中，shouldClear 必须为 false")
        }

        XCTAssertTrue(clearSet.contains(ImportBatchStore.storageKey))
        XCTAssertTrue(clearSet.contains("import.lastReceipt"))
        XCTAssertTrue(clearSet.contains(SearchHistory.storageKey))
        XCTAssertTrue(clearSet.contains(BrainCardIgnoreStore.storageKey))
        XCTAssertTrue(clearSet.contains(CaptureDefaults.lastAccountKey))
        XCTAssertTrue(clearSet.contains(CaptureDefaults.lastCategoryKey))
        XCTAssertTrue(clearSet.contains(MerchantRuleProposalStore.storageKey))
        XCTAssertTrue(clearSet.contains(ScreenshotImportStore.storageKey))
        XCTAssertTrue(clearSet.contains(ClaimReminderStore.key))
        XCTAssertTrue(clearSet.contains(BookScope.key))
        XCTAssertTrue(clearSet.contains("onboarding.completed"))

        XCTAssertTrue(preservedSet.contains(Theme.skinIDKey))
        XCTAssertTrue(preservedSet.contains(Theme.accentHexKey))
        XCTAssertTrue(preservedSet.contains(CategoryIcon.styleKey))
        XCTAssertTrue(preservedSet.contains(Haptics.enabledKey))
        XCTAssertTrue(preservedSet.contains("security.lockEnabled"))
        XCTAssertTrue(preservedSet.contains(NotificationService.enabledKey))
        XCTAssertTrue(preservedSet.contains(PeriodPreference.storageKey))
    }

    // MARK: - 7. shouldClear 策略：白名单优先、精确集合、安全前缀与动态缓存前缀

    func testShouldClearUsesWhitelistExactSetAndPrefixes() {
        XCTAssertTrue(ResetDataCleaner.shouldClear(key: "import.batches"))
        XCTAssertTrue(ResetDataCleaner.shouldClear(key: "import.lastReceipt"))
        XCTAssertFalse(ResetDataCleaner.shouldClear(key: "ui.skinID"))
        XCTAssertFalse(ResetDataCleaner.shouldClear(key: "ui.accentHex"))
        XCTAssertFalse(ResetDataCleaner.shouldClear(key: "security.lockEnabled"))
        XCTAssertFalse(ResetDataCleaner.shouldClear(key: "security.futureBiometricToggle"), "security. 前缀一律保护")
        XCTAssertFalse(ResetDataCleaner.shouldClear(key: "brand.newUnauditedSetting"), "未知 key 默认保守保留")

        // 动态 UUID 后缀缓存前缀规则：命中清理前缀则删，但白名单/安全前缀永远优先
        let dynamicKey = "cache.bookSummary.\(UUID().uuidString)"
        XCTAssertTrue(ResetDataCleaner.shouldClear(
            key: dynamicKey,
            clearKeys: [],
            preservedKeys: ResetDataCleaner.preservedPreferenceKeys,
            clearPrefixes: ["cache.bookSummary."],
            preservedPrefixes: ResetDataCleaner.preservedKeyPrefixes
        ))
        XCTAssertFalse(ResetDataCleaner.shouldClear(
            key: "security.\(UUID().uuidString)",
            clearKeys: [],
            preservedKeys: [],
            clearPrefixes: ["security."],
            preservedPrefixes: ["security."]
        ))
        XCTAssertFalse(ResetDataCleaner.shouldClear(
            key: "ui.skinID",
            clearKeys: ["ui.skinID"],
            preservedKeys: ["ui.skinID"],
            clearPrefixes: [],
            preservedPrefixes: []
        ), "白名单必须压过清理集合")
    }

    // MARK: - 8. 只清理注入的 defaults，不碰其它 suite 或 .standard

    func testApplyNonModelCleanupOnlyMutatesInjectedDefaults() {
        let (suiteA, defaultsA) = makeDefaults()
        let (suiteB, defaultsB) = makeDefaults()
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
        }

        XCTAssertTrue(defaultsA !== UserDefaults.standard, "测试必须运行在独立 suite 上而非 .standard")
        XCTAssertTrue(defaultsB !== defaultsA)

        for target in [defaultsA, defaultsB] {
            ImportBatchStore.save([makeSampleBatch()], defaults: target)
            target.set(Data([0x01]), forKey: "import.lastReceipt")
            target.set("stale-uuid", forKey: "entry.lastAccountId")
            target.set("keep-skin", forKey: "ui.skinID")
        }

        ResetDataCleaner.applyNonModelCleanup(defaults: defaultsA)

        XCTAssertNil(defaultsA.data(forKey: "import.lastReceipt"))
        XCTAssertNil(defaultsA.string(forKey: "entry.lastAccountId"))
        XCTAssertEqual(defaultsA.string(forKey: "ui.skinID"), "keep-skin")

        // suite B 完全未受影响
        XCTAssertNotNil(defaultsB.data(forKey: ImportBatchStore.storageKey))
        XCTAssertEqual(ImportBatchStore.load(defaults: defaultsB, now: fixedNow).count, 1)
        XCTAssertNotNil(defaultsB.data(forKey: "import.lastReceipt"))
        XCTAssertEqual(defaultsB.string(forKey: "entry.lastAccountId"), "stale-uuid")
        XCTAssertEqual(defaultsB.string(forKey: "ui.skinID"), "keep-skin")
    }

    // MARK: - 9. 两个新增 clear 方法本身的行为

    func testStoreClearMethodsTargetExpectedStorageKeys() throws {
        let (suiteName, defaults) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        ImportBatchStore.save([makeSampleBatch()], defaults: defaults)
        XCTAssertFalse(ImportBatchStore.load(defaults: defaults, now: fixedNow).isEmpty)
        ImportBatchStore.clear(defaults: defaults)
        XCTAssertNil(defaults.data(forKey: ImportBatchStore.storageKey))
        XCTAssertTrue(ImportBatchStore.load(defaults: defaults, now: fixedNow).isEmpty)

        let receipt = makeSampleReceipt()
        defaults.set(try JSONEncoder().encode(receipt), forKey: "import.lastReceipt")
        XCTAssertNotNil(defaults.data(forKey: "import.lastReceipt"))
        ImportReceipt.clear(defaults: defaults)
        XCTAssertNil(defaults.data(forKey: "import.lastReceipt"), "ImportReceipt.clear 必须删掉它实际读写的 key")

        // 幂等：空数据再 clear 一次不报错
        ImportBatchStore.clear(defaults: defaults)
        ImportReceipt.clear(defaults: defaults)
    }

    // MARK: - 10. 源码守门：wipe 顺序、保留既有步骤、两个 clear 存在、文案一致

    func testResetDataViewAndStoresSourceGuards() throws {
        let resetSource = try readSource("Ledger/Features/Settings/ResetDataView.swift")
        XCTAssertTrue(resetSource.contains("ResetDataCleaner.applyNonModelCleanup(defaults: .standard)"), "wipe 必须调用 ResetDataCleaner")

        let saveRange = try XCTUnwrap(resetSource.range(of: "guard PersistenceGuard.save(context"))
        let cleanRange = try XCTUnwrap(resetSource.range(of: "ResetDataCleaner.applyNonModelCleanup(defaults: .standard)"))
        let seedRange = try XCTUnwrap(resetSource.range(of: "SeedData.bootstrapIfNeeded(context: context)"))
        XCTAssertLessThan(saveRange.lowerBound, cleanRange.lowerBound, "非模型缓存清理必须在数据库保存成功之后")
        XCTAssertLessThan(cleanRange.lowerBound, seedRange.lowerBound, "非模型缓存清理必须在种子重建之前，避免清掉新写入的种子版本号")

        // 保留原有数据库一致性步骤
        XCTAssertTrue(resetSource.contains("BookScope.setCurrent(nil)"))
        XCTAssertTrue(resetSource.contains("NotificationService.reschedule(context: context)"))
        XCTAssertTrue(resetSource.contains("UserDefaults.standard.removeObject(forKey: \"seed.categories.version\")"))
        XCTAssertTrue(resetSource.contains("UserDefaults.standard.removeObject(forKey: \"onboarding.completed\")"))
        XCTAssertTrue(resetSource.contains("LedgerPushHeader(\"初始化数据\""))
        XCTAssertFalse(resetSource.contains(".navigationBarTitleDisplayMode(.inline)"))

        // 文案与实际行为一致：不再声称删「设置」，且如实说明保留偏好与重进初始引导
        XCTAssertFalse(resetSource.contains("账单与设置，然后重建默认分类"), "旧文案与保留偏好的行为矛盾，不应残留")
        XCTAssertTrue(resetSource.contains("皮肤、主题色、图标风格、触感、提醒开关与面容锁偏好"))
        XCTAssertTrue(resetSource.contains("下次启动会重新进入初始引导（可跳过）"))
        XCTAssertTrue(resetSource.contains("导入批次") && resetSource.contains("导入回执"))

        // ImportBatchStore.clear 在 ImportBatchStore enum 内
        let writerSource = try readSource("Ledger/Capture/CaptureWriter.swift")
        let batchStoreStart = try XCTUnwrap(writerSource.range(of: "enum ImportBatchStore")).lowerBound
        let batchStoreBody = String(writerSource[batchStoreStart...])
        XCTAssertTrue(batchStoreBody.contains("static func clear(defaults: UserDefaults = .standard)"))
        XCTAssertTrue(batchStoreBody.contains("defaults.removeObject(forKey: storageKey)"))

        // ImportReceipt.clear 在 ImportReceipt struct 内，且 key 字面量与清理清单一致
        let importSource = try readSource("Ledger/Data/Store/ImportService.swift")
        let receiptStart = try XCTUnwrap(importSource.range(of: "struct ImportReceipt")).lowerBound
        let receiptEnd = try XCTUnwrap(importSource.range(of: "enum ImportError")).lowerBound
        let receiptBody = String(importSource[receiptStart..<receiptEnd])
        XCTAssertTrue(receiptBody.contains("static func clear(defaults: UserDefaults = .standard)"))
        XCTAssertTrue(receiptBody.contains("defaults.removeObject(forKey: key)"))
        XCTAssertTrue(receiptBody.contains("private static let key = \"import.lastReceipt\""), "若 ImportReceipt.key 改名/改值，请同步 nonModelKeysToClear")
        XCTAssertTrue(ResetDataCleaner.nonModelKeysToClear.contains("import.lastReceipt"))
    }

    // MARK: - 11. 红线源码检查（禁用子串、纯 Foundation）

    func testCleanerAndResetViewSourceAvoidForbiddenAPIs() throws {
        for relative in [
            "Ledger/Domain/ResetDataCleaner.swift",
            "Ledger/Features/Settings/ResetDataView.swift"
        ] {
            let source = try readSource(relative)
            XCTAssertFalse(source.isEmpty, "\(relative) 应可读")
            XCTAssertFalse(source.contains(".shadow("), relative)
            XCTAssertFalse(source.contains("glassEffect"), relative)
            XCTAssertFalse(source.contains("SectorMark"), relative)
            XCTAssertFalse(source.contains(".fileImporter("), relative)
        }

        let cleanerSource = try readSource("Ledger/Domain/ResetDataCleaner.swift")
        XCTAssertTrue(cleanerSource.contains("import Foundation"))
        XCTAssertFalse(cleanerSource.contains("import SwiftUI"), "清理器保持纯 Foundation，不依赖 UI")
        XCTAssertFalse(cleanerSource.contains("import SwiftData"), "清理器不直接操作 SwiftData 上下文")

        let resetSource = try readSource("Ledger/Features/Settings/ResetDataView.swift")
        XCTAssertFalse(resetSource.contains("Divider"), "禁裸 Divider")
        let cornerChunks = resetSource.components(separatedBy: "cornerRadius(").dropFirst()
        for chunk in cornerChunks {
            let trimmed = chunk.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
            XCTAssertNotEqual(trimmed.first?.isNumber, true, "Features 下禁数字 cornerRadius(")
        }
    }

    // MARK: - Helpers

    private func checkoutRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent() // LedgerTests
        url.deleteLastPathComponent() // checkout root
        return url
    }

    private func readSource(_ relativePath: String) throws -> String {
        let url = checkoutRoot().appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }
}
