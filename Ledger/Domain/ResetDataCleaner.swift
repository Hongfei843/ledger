import Foundation

/// 初始化数据（清库）时的非 SwiftData 模型状态清理器。
///
/// 背景：导入批次卡片（`ImportBatchStore`）、上次导入回执（`ImportReceipt`）、重复忽略集合、
/// 提醒卡片忽略、上次使用的账户/分类 UUID 等都存在 `UserDefaults` 里。只删 SwiftData 模型会让
/// 已删除的账户/分类/流水留下悬空引用，用户点完「初始化数据」仍能在导入页看到导入记录。
///
/// 原则：
/// - `shouldClear` 纯函数保持显式清单判定；`applyNonModelCleanup` 在显式清理后追加反向白名单兜底，除偏好/安全/Apple 系统 key 外业务缓存一律清除；
/// - 清业务数据绝不清外观与安全偏好（见 `preservedPreferenceKeys` 与 `preservedKeyPrefixes`）；
/// - 不读写其它 suite（`Ledger` 内无 `UserDefaults(suiteName:)` 业务缓存，也无小组件共享 suite），
///   所有删除只作用于注入的 `defaults`，纯函数式判定便于单测与重复调用（幂等）。
enum ResetDataCleaner {
    /// 初始化数据时需要清除的全部固定非模型业务缓存 key（数组内无重复，且与保留列表零交集）。
    static let nonModelKeysToClear: [String] = [
        // 导入批次与「上次导入」回执（本次反馈根因：流水删掉后批次卡和回执仍在）
        "import.batches",                // ImportBatchStore.storageKey
        "import.lastReceipt",            // ImportReceipt.key（private，另由 ImportReceipt.clear 清理）

        // 去重忽略、卡片忽略、按报销单 UUID 存的跟进提醒时间
        "health.ignoredDuplicates",      // DuplicateReviewView @AppStorage（DuplicateIgnoreStore 编码值）
        "brain.ignoredCards",            // BrainCardIgnoreStore.storageKey
        "ui.claimReminders.v1",          // ClaimReminderStore.key（key 字典内层是已删 Claim UUID）

        // 免确认捕获与记一笔记住的上次账户/分类 UUID（均指向已被删除的模型）
        "capture.lastAccountId",         // CaptureDefaults.lastAccountKey
        "capture.lastCategoryId",        // CaptureDefaults.lastCategoryKey
        "entry.lastCategoryId",          // EntrySheet.lastCategoryKey（private）
        "entry.lastAccountId",           // EntrySheet.lastAccountKey（private）

        // 未确认草稿队列、免确认撤销条回执、60 秒幂等窗口、商家规则提案、截图导入暂存草稿
        "capture.pendingDrafts",         // CaptureDraftStore.storageKey
        "capture.lastAutoCommit",        // CaptureDraftStore.autoCommitKey（撤销条指向已删 txnId）
        "capture.recentKeys",            // CaptureIdempotency.storageKey
        "capture.merchantRuleProposals", // MerchantRuleProposalStore.storageKey（引用旧 bookID/categoryID）
        "screenshot.pendingDraft",       // ScreenshotImportStore.storageKey

        // 最近搜索词缓存、当前账本 UUID（SavedSearch 是用户主动保存的条件，不在此列）
        "search.recentKeywords",         // SearchHistory.storageKey
        "book.currentId",                // BookScope.key（wipe 同时保留 BookScope.setCurrent(nil)）

        // 种子分类版本号与初始引导标记（沿用原 wipe 行为；在 SeedData 重建前清除）
        "seed.categories.version",       // SeedData.versionKey（private）
        "onboarding.completed",          // 原 wipe 已删此标记：下次冷启动重新进入初始引导（可跳过）

        // 一次性动作/文件交接标记（避免清库后紧接着消费旧指令弹出记账或导入旧文件）
        "intent.pendingAction",          // IntentBridge.pendingKey
        "quick.pendingAction",           // AppDelegate.pendingQuickActionKey
        "files.pendingURL"               // AppDelegate.pendingFileURLKey
    ]

    /// 清业务数据绝不清外观与安全偏好（同时保留纯偏好型查看习惯与用户主动保存的配置）。
    static let preservedPreferenceKeys: [String] = [
        "ui.skinID",                // Theme.skinIDKey：皮肤
        "ui.accentHex",             // Theme.accentHexKey：主题色
        "ui.iconStyle",             // CategoryIcon.styleKey：分类图标风格（SettingsView.iconStyle）
        "feedback.hapticsEnabled",  // Haptics.enabledKey：触感开关
        "security.lockEnabled",     // 面容/密码锁开关（安全红线，绝不删除）
        "ui.reminders.enabled",     // NotificationService.enabledKey：本地提醒总开关
        "entry.keepGoingAfterSave", // EntrySheet @AppStorage：记一笔「保存后继续记」偏好
        "home.periodPreference",    // PeriodPreference.storageKey：首页日/周/月/年查看周期偏好
        "stats.lastCaliber",        // StatsView @AppStorage：统计口径偏好（现金流/个人消费/垫付）
        "search.saved",             // SavedSearchStore.key：用户主动保存的搜索条件（非缓存）
        "backup.lastExportAt",      // BackupService.lastBackupKey：上次导出备份时间（已导出备份仍存在）
        "backup.lastRestoreAt",     // BackupService.lastRestoreKey：上次恢复备份时间
        "entry.categorySortMode",   // CategorySortPreference.defaultsKey：排序交互偏好，不随业务缓存重置
        "ui.accentFollowsSkin.v1",  // LedgerApp 一次性迁移标记：删掉会导致下次启动覆盖保留的主题色
        "ui.accentFollowsSkin.v2"   // LedgerApp v2 平滑过渡标记：同上
    ]

    /// 动态拼接的非模型业务缓存 key 前缀（例如按账本/账户 UUID 分片的缓存前缀）。
    /// 已全量排查 `Ledger` 所有 `forKey:` 与 `@AppStorage` 调用点，当前均为固定 key、无动态 UUID 后缀 key；
    /// 后续若新增 `<前缀>.<UUID>` 业务缓存，在此登记前缀即可被 `shouldClear` 与清理流程覆盖。
    static let nonModelKeyPrefixesToClear: [String] = []

    /// 保留的安全 key 前缀：任何 `security.*` 开关/标记一律不删，避免误伤生物识别与应用锁状态。
    static let preservedKeyPrefixes: [String] = [
        "security."
    ]

    /// 判断某个 `UserDefaults` key 是否属于初始化数据时应清除的非模型业务状态。
    /// 未知 key 默认返回 `false`（保守保留），防止未来新增偏好被误删。
    static func shouldClear(key: String) -> Bool {
        shouldClear(
            key: key,
            clearKeys: nonModelKeysToClear,
            preservedKeys: preservedPreferenceKeys,
            clearPrefixes: nonModelKeyPrefixesToClear,
            preservedPrefixes: preservedKeyPrefixes
        )
    }

    /// 纯函数分类规则：白名单（精确 key + 保留前缀）优先于一切清理规则；
    /// 其次匹配明确清理集合或清理前缀；均不命中时保留。
    static func shouldClear(
        key: String,
        clearKeys: [String],
        preservedKeys: [String],
        clearPrefixes: [String],
        preservedPrefixes: [String]
    ) -> Bool {
        if preservedKeys.contains(key) { return false }
        if preservedPrefixes.contains(where: { key.hasPrefix($0) }) { return false }
        if clearKeys.contains(key) { return true }
        return clearPrefixes.contains { key.hasPrefix($0) }
    }

    /// 清理注入的 `defaults` 中全部非模型业务数据与缓存（不触碰外观、安全偏好与其它 suite）。
    ///
    /// 调用时机：必须在 `PersistenceGuard.save` 成功返回 `true` 之后、
    /// `SeedData.bootstrapIfNeeded(context:)` 之前调用；保存失败回滚时不得调用。
    /// 幂等：连续调用任意次数结果一致，空 suite 调用也不会出错。
    static func applyNonModelCleanup(defaults: UserDefaults = .standard) {
        // 专用存储入口清理（其中 ImportReceipt.key 为 private，经由此入口确保一致）。
        ImportBatchStore.clear(defaults: defaults)
        ImportReceipt.clear(defaults: defaults)

        // 固定 key 显式删除（再过一遍白名单防线，保证与 shouldClear 策略一致）。
        for key in nonModelKeysToClear where shouldClear(key: key) {
            defaults.removeObject(forKey: key)
        }

        // 若未来登记了动态缓存前缀，仅扫描并删除同时命中前缀且未被白名单保护的 key。
        if !nonModelKeyPrefixesToClear.isEmpty {
            let prefixes = nonModelKeyPrefixesToClear
            let existingKeys = defaults.dictionaryRepresentation().keys
            for existingKey in existingKeys where prefixes.contains(where: { existingKey.hasPrefix($0) }) && shouldClear(key: existingKey) {
                defaults.removeObject(forKey: existingKey)
            }
        }

        // 反向白名单兜底：除明确保留的外观/安全偏好、security. 前缀与 Apple 系统自身全局 key 外，
        // 其余所有业务/缓存/UUID 引用 key 一律清除，杜绝后续新增业务 key 未登记导致「初始化后仍有旧记录」。
        let keepExact = Set(preservedPreferenceKeys)
        let systemPrefixes = ["Apple", "NS", "UB", "com.apple.", "NSInterface", "NSWindow"]
        for key in defaults.dictionaryRepresentation().keys {
            if keepExact.contains(key) { continue }
            if preservedKeyPrefixes.contains(where: { key.hasPrefix($0) }) { continue }
            if systemPrefixes.contains(where: { key.hasPrefix($0) }) { continue }
            defaults.removeObject(forKey: key)
        }
    }
}
