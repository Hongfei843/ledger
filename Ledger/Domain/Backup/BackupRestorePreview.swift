import Foundation

/// 恢复前预览（docs39 §2.5 / docs43 §4.2 / DEF-16）：
/// 在用户点「恢复」之前给出版本、新增/重叠 UUID 与审计提示，绝不自动修数据。
struct BackupRestorePreview: Equatable {
    let formatVersion: Int
    let newToDeviceTxnIDs: Int
    let overlappingTxnIDs: Int
    let duplicateInsideBackup: Int
    let auditHintCount: Int

    var isBlockedByDuplicates: Bool { duplicateInsideBackup > 0 }

    var summaryText: String {
        var parts = [
            "新增 \(newToDeviceTxnIDs) 笔",
            "本机已有 \(overlappingTxnIDs) 笔"
        ]
        if duplicateInsideBackup > 0 { parts.append("备份内重复 \(duplicateInsideBackup) 处") }
        if auditHintCount > 0 { parts.append("完整性提示 \(auditHintCount) 条") }
        return parts.joined(separator: " · ")
    }
}

enum BackupRestorePreviewBuilder {
    static func make(
        _ backup: LedgerBackup,
        existingTxnIDs: Set<UUID> = [],
        existingAccountIDs: Set<UUID> = []
    ) -> BackupRestorePreview {
        let backupTxnIDs = backup.txns.map(\.id)
        let uniqueTxnIDs = Set(backupTxnIDs)
        let newTxns = uniqueTxnIDs.subtracting(existingTxnIDs).count
        let overlap = uniqueTxnIDs.intersection(existingTxnIDs).count
        let audit = BackupPreflightAudit.audit(backup).findings
        let duplicateCount = audit.filter { $0.code == "DUPLICATE_ID" }.count
        let hints = audit.filter { $0.code != "DUPLICATE_ID" }.count
        _ = existingAccountIDs // 账户重叠仅用于未来扩展；当前预览聚焦流水与完整性审计。
        return BackupRestorePreview(
            formatVersion: backup.formatVersion,
            newToDeviceTxnIDs: newTxns,
            overlappingTxnIDs: overlap,
            duplicateInsideBackup: duplicateCount,
            auditHintCount: hints
        )
    }
}
