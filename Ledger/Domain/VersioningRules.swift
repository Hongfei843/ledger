import Foundation

/// 2.0 版本线命名与构建号防倒退规则（与 `.github/workflows/build.yml` 的 bash 计算保持一致）。
/// 用户拍板：1.0.x 终结于 1.0.585；M1 首版封版显式 `2.0.0`，日常迭代 `2.0.<run_number>`；
/// `CURRENT_PROJECT_VERSION` 必须 ≥586 且单调递增（若删库重建 run 从 1 重算，则取 `585 + run`）。
enum VersioningRules {
    static let marketingPrefix = "2.0"
    static let legacyMaxBuildNumber = 585
    static let minimumBuildNumber = 586

    static func buildNumber(runNumber: Int) -> Int {
        guard runNumber >= minimumBuildNumber else {
            return legacyMaxBuildNumber + max(0, runNumber)
        }
        return runNumber
    }

    static func marketingVersion(runNumber: Int, override: String? = nil) -> String {
        if let override {
            let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "\(marketingPrefix).\(runNumber)"
    }
}
