import SwiftUI
import SwiftData
import UIKit

@main
struct LedgerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let container: ModelContainer? = ModelContainerFactory.make()

    init() {
        // 主题色统一跟随外观皮肤：升级时一次性把旧版独立选过的强调色残留（如奶咖底配粉/黄按钮）对齐到当前皮肤默认强调色。
        // 之后切皮肤由 selectSkin 同步写 accentHex；DesignSystem 对比度测试直接写 UserDefaults 的测试路径不受影响。
        let defaults = UserDefaults.standard
        let flagKey = "ui.accentFollowsSkin.v1"
        if !defaults.bool(forKey: flagKey) {
            defaults.set(Theme.skin.defaultAccentHex, forKey: Theme.accentHexKey)
            defaults.set(true, forKey: flagKey)
        }
        // v2 皮肤精调平滑过渡：若用户当前 accent 仍是旧版皮肤默认色（非自定义色），跟随升级到该皮肤精调后的新默认色。
        let v2Key = "ui.accentFollowsSkin.v2"
        if !defaults.bool(forKey: v2Key) {
            let legacyDefaults = ["2F4A40", "1478D4", "7A5C3E", "6D4C9C"]
            if let cur = defaults.string(forKey: Theme.accentHexKey), legacyDefaults.contains(cur.uppercased()) {
                defaults.set(Theme.skin.defaultAccentHex, forKey: Theme.accentHexKey)
            }
            defaults.set(true, forKey: v2Key)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let container {
                RootTabView()
                    .modelContainer(container)
                    .tint(Theme.accent)
            } else {
                BootErrorView()
            }
        }
    }
}

/// 数据初始化失败时的可读错误页，不允许白屏。
struct BootErrorView: View {
    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(Theme.warning)
            Text("数据初始化失败")
                .font(.headline)
            Text("请尝试从备份恢复，或重新安装应用。")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(Theme.Spacing.xl)
    }
}
