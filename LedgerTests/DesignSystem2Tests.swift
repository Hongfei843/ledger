import XCTest
import SwiftUI
import UIKit
@testable import Ledger

/// 2.0 设计系统守门测试：
/// - 4 套皮肤 × 全部主题色与皮肤默认色 × 深浅色 的全部表面文字/图标/选中底对比度；
/// - 表面明度差与 `accentSoft` 选中底可见性（防 DEF-26 底色糊复发）；
/// - 全仓源码反模式扫描（零 `.shadow` 底唇/文字投影、零 `.fileImporter` 回归、零 `SectorMark`、零 `glassEffect`、Features 零数字圆角散值）。
final class DesignSystem2Tests: XCTestCase {

    private func resolved(_ color: Color, style: UIUserInterfaceStyle) -> UIColor {
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
    }

    private func contrast(_ a: Color, _ b: Color, style: UIUserInterfaceStyle) -> CGFloat {
        resolved(a, style: style).contrastRatio(against: resolved(b, style: style))
    }

    private func withSkinAndAccent<T>(_ skin: ThemeSkin, accentHex: String, _ body: () throws -> T) rethrows -> T {
        let defaults = UserDefaults.standard
        let prevSkin = defaults.string(forKey: Theme.skinIDKey)
        let prevAccent = defaults.string(forKey: Theme.accentHexKey)
        defaults.set(skin.rawValue, forKey: Theme.skinIDKey)
        defaults.set(accentHex, forKey: Theme.accentHexKey)
        defer {
            if let prevSkin { defaults.set(prevSkin, forKey: Theme.skinIDKey) } else { defaults.removeObject(forKey: Theme.skinIDKey) }
            if let prevAccent { defaults.set(prevAccent, forKey: Theme.accentHexKey) } else { defaults.removeObject(forKey: Theme.accentHexKey) }
        }
        return try body()
    }

    private var allAccentHexes: [String] {
        var list = Theme.presets.map { String(format: "%06X", $0.hex) }
        for skin in ThemeSkin.allCases where !list.contains(skin.defaultAccentHex) {
            list.append(skin.defaultAccentHex)
        }
        return list
    }

    func testEverySkinAndAccentPassesAllSurfaceTextAndSemanticContrast() {
        XCTAssertEqual(ThemeSkin.allCases.count, 4, "首版内置 4 套精选皮肤")
        for skin in ThemeSkin.allCases {
            for accentHex in allAccentHexes {
                withSkinAndAccent(skin, accentHex: accentHex) {
                    for style in [UIUserInterfaceStyle.light, .dark] {
                        let mode = style == .dark ? "深色" : "浅色"
                        let context = "\(skin.displayName) accent=\(accentHex) \(mode)"
                        let surfaces = [
                            ("页面底", Theme.pageBackground),
                            ("卡片底", Theme.cardBackground),
                            ("轨道浅面", Theme.subtleBackground),
                            ("主卡面", Theme.heroSurface),
                            ("底栏底", Theme.tabBarFill)
                        ]
                        for (surfaceName, surface) in surfaces {
                            XCTAssertGreaterThanOrEqual(contrast(Theme.textSecondary, surface, style: style), 4.5, "\(context) 二级文字在\(surfaceName)上不足 4.5")
                            XCTAssertGreaterThanOrEqual(contrast(Theme.textTertiary, surface, style: style), 4.5, "\(context) 三级文字在\(surfaceName)上不足 4.5")
                            XCTAssertGreaterThanOrEqual(contrast(Theme.accent, surface, style: style), 4.5, "\(context) 强调色文字在\(surfaceName)上不足 4.5")
                            XCTAssertGreaterThanOrEqual(contrast(Theme.income, surface, style: style), 4.5, "\(context) 收入色在\(surfaceName)上不足 4.5")
                            XCTAssertGreaterThanOrEqual(contrast(Theme.warning, surface, style: style), 4.5, "\(context) 警告色在\(surfaceName)上不足 4.5")
                            XCTAssertGreaterThanOrEqual(contrast(Theme.danger, surface, style: style), 4.5, "\(context) 危险色在\(surfaceName)上不足 4.5")
                        }
                        XCTAssertGreaterThanOrEqual(contrast(Theme.accent, Theme.accentSoft, style: style), 4.5, "\(context) 强调色在选中浅底上不足 4.5")
                        XCTAssertGreaterThanOrEqual(contrast(Theme.accentSolid, Color(.white), style: style), 4.5, "\(context) 实心按钮白字对比不足 4.5")
                    }
                }
            }
        }
    }

    func testSurfaceAndSelectionSeparationIsVisiblyPulledApart() {
        for skin in ThemeSkin.allCases {
            for accentHex in allAccentHexes {
                withSkinAndAccent(skin, accentHex: accentHex) {
                    for style in [UIUserInterfaceStyle.light, .dark] {
                        let mode = style == .dark ? "深色" : "浅色"
                        let context = "\(skin.displayName) accent=\(accentHex) \(mode)"
                        let page = Theme.pageBackground
                        let card = Theme.cardBackground
                        let subtle = Theme.subtleBackground
                        let tab = Theme.tabBarFill
                        let soft = Theme.accentSoft
                        XCTAssertGreaterThanOrEqual(contrast(subtle, page, style: style), 1.08, "\(context) subtleBackground 与页底太接近（DEF-26）")
                        XCTAssertGreaterThanOrEqual(contrast(subtle, card, style: style), 1.08, "\(context) subtleBackground 与卡底太接近")
                        XCTAssertGreaterThanOrEqual(contrast(card, page, style: style), style == .light ? 1.05 : 1.05, "\(context) 卡片与页底无层次")
                        XCTAssertGreaterThanOrEqual(contrast(soft, card, style: style), 1.12, "\(context) accentSoft 与卡片底几乎同色")
                        XCTAssertGreaterThanOrEqual(contrast(soft, tab, style: style), 1.12, "\(context) accentSoft 与底栏底几乎同色（选中胶囊看不见）")
                    }
                }
            }
        }
    }

    func testAllSkinsHaveDistinctSurfacePalettes() {
        let pages = Set(ThemeSkin.allCases.map { String(format: "%06X", $0.lightPalette.page) })
        XCTAssertEqual(pages.count, ThemeSkin.allCases.count, "每套皮肤的浅色页面底 token 应有差异")
    }

    func testUnifiedMotionTokensAllRespectReduceMotion() {
        let tokens: [Animation] = [
            Theme.Motion.springStandard,
            Theme.Motion.springKind,
            Theme.Motion.springEnter,
            Theme.Motion.snapReel
        ]
        for token in tokens {
            XCTAssertNil(Theme.Motion.resolved(token, reduceMotion: true))
            XCTAssertNotNil(Theme.Motion.resolved(token, reduceMotion: false))
        }
    }

    func testCategoryBarPaletteIsStableByCategoryNameAndNeutralForOther() {
        XCTAssertEqual(CategoryBarPalette.pastelHexes.count, 6)
        XCTAssertEqual(CategoryBarPalette.pastelHexes, [0xEA6084, 0xF0904E, 0xF6D260, 0x54B496, 0x4284DE, 0x6C63D8])
        XCTAssertEqual(CategoryBarPalette.hex(forCategoryName: "其他"), CategoryBarPalette.neutralHex)
        XCTAssertEqual(CategoryBarPalette.hex(forCategoryName: "未分类"), CategoryBarPalette.neutralHex)

        let names = ["餐饮", "交通出行", "房租居住", "娱乐", "医疗", "宠物", "服饰鞋包", "买菜水果"]
        for name in names {
            let first = CategoryBarPalette.hex(forCategoryName: name)
            XCTAssertTrue(CategoryBarPalette.pastelHexes.contains(first))
            // 打乱顺序后再次取色不变（同分类跨月/跨页/跨名次同色）
            for _ in 0..<5 {
                XCTAssertEqual(CategoryBarPalette.hex(forCategoryName: name), first)
            }
        }
    }

    func testCalendarHeatScaleSolidStepsAndTextContrast() {
        for skin in ThemeSkin.allCases {
            for dark in [false, true] {
                let cardHex = skin.palette(dark: dark).card
                let accentHex = UInt32(skin.defaultAccentHex, radix: 16) ?? 0x2F4A40
                let fills = CalendarHeatScale.fills(accentHex: accentHex, cardHex: cardHex, dark: dark)
                XCTAssertEqual(fills.count, 5)
                XCTAssertEqual(Set(fills).count, 5, "热力 5 档色阶必须互不相同")
                for i in 1..<fills.count {
                    let textHex = CalendarHeatScale.textHex(forFill: fills[i])
                    XCTAssertGreaterThanOrEqual(SolidColorMath.contrast(textHex, fills[i]), 4.5, "热力第 \(i) 档文字对比不足 4.5")
                    if dark {
                        XCTAssertGreaterThan(SolidColorMath.luminance(fills[i]), SolidColorMath.luminance(fills[i - 1]), "深色热力应逐档变亮")
                    } else {
                        XCTAssertLessThan(SolidColorMath.luminance(fills[i]), SolidColorMath.luminance(fills[i - 1]), "浅色热力应逐档变深")
                    }
                }
                XCTAssertGreaterThanOrEqual(SolidColorMath.contrast(CalendarHeatScale.textHex(forFill: fills[0]), fills[0]), 4.5)
            }
        }
    }

    func testLedgerNumericSplitHandlesSignsCommasAndDecimals() {
        let p1 = NumericSplit.parts(fromFormatted: "-¥12,345.06")
        XCTAssertEqual(p1.integer, "-¥12,345")
        XCTAssertEqual(p1.fraction, ".06")

        let p2 = NumericSplit.parts(fromFormatted: "¥80.00")
        XCTAssertEqual(p2.integer, "¥80")
        XCTAssertEqual(p2.fraction, ".00")

        let p3 = NumericSplit.parts(fromFormatted: "+¥0.50")
        XCTAssertEqual(p3.integer, "+¥0")
        XCTAssertEqual(p3.fraction, ".50")

        XCTAssertEqual(NumericSplit.numericValue(fromFormatted: "-¥1,234.56"), -1234.56, accuracy: 0.0001)
        XCTAssertEqual(NumericSplit.numericValue(fromFormatted: "+¥32.50"), 32.5, accuracy: 0.0001)
    }

    // MARK: - 源码级反模式守门（防 DEF-23–26 / DEF-45 / 玻璃 / 环图 复发）

    private func checkoutRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent() // LedgerTests
        url.deleteLastPathComponent() // checkout root
        return url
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

    private func readSource(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func testNoShadowLipOrTextShadowAnywhereInAppSources() {
        let files = swiftFiles(under: "Ledger")
        XCTAssertGreaterThan(files.count, 100, "应当扫描到完整 Ledger 源码树")
        for file in files {
            let source = readSource(file)
            XCTAssertFalse(source.contains(".shadow("), "禁止在 App 源码中使用 .shadow 画底唇或投影：\(file.lastPathComponent)")
            XCTAssertFalse(source.contains("glassEffect"), "禁止液态玻璃 API：\(file.lastPathComponent)")
            XCTAssertFalse(source.contains("SectorMark"), "环图 SectorMark 必须保持 0：\(file.lastPathComponent)")
            XCTAssertFalse(source.contains(".fileImporter("), "禁止回归 .fileImporter（防 CSV 选不了）：\(file.lastPathComponent)")
        }
    }

    func testFeaturesHaveZeroNumericCornerRadiusAndSettingsHasExplicitHairline() {
        for file in swiftFiles(under: "Ledger/Features") {
            let source = readSource(file)
            let chunks = source.components(separatedBy: "cornerRadius(").dropFirst()
            for chunk in chunks {
                let trimmed = chunk.drop(while: { $0 == " " || $0 == "\t" || $0 == "\n" })
                XCTAssertNotEqual(trimmed.first?.isNumber, true, "\(file.lastPathComponent) 不得再写数字散值 cornerRadius，请用 Theme.Radius token")
            }
        }

        let settings = readSource(checkoutRoot().appendingPathComponent("Ledger/Features/Settings/SettingsView.swift"))
        XCTAssertFalse(settings.isEmpty)
        XCTAssertFalse(settings.contains("Divider("), "SettingsView 禁止再用 Divider（DEF-23 竖线根因）")
        XCTAssertFalse(settings.contains(".overlay(alignment: .bottom)"), "SettingsView 禁止 overlay 对齐底部分隔线")
        XCTAssertTrue(settings.contains("LedgerHairline"))

        let stats = readSource(checkoutRoot().appendingPathComponent("Ledger/Features/Stats/StatsView.swift"))
        XCTAssertTrue(stats.contains("LedgerPageHeader(\"洞察\""), "洞察页大标题必须与底栏统一为「洞察」")
        XCTAssertFalse(stats.contains("SectorMark"))

        let today = readSource(checkoutRoot().appendingPathComponent("Ledger/Features/Today/TodayHomeView.swift"))
        XCTAssertFalse(today.contains("entryFAB"), "首页右下 FAB 已取消")
        XCTAssertFalse(today.contains("today.entryFab"))
        if let heroRange = today.range(of: "TodayHeroSection("), let scrollRange = today.range(of: "ScrollView {") {
            XCTAssertLessThan(heroRange.lowerBound, scrollRange.lowerBound, "月总览 Hero 必须位于 ScrollView 之前固定，不能放进滚动列表")
        } else {
            XCTFail("TodayHomeView 应包含固定 TodayHeroSection 与下方 ScrollView")
        }
    }

    func testMonthReelUsesCanvasSprocketsAndFullWidthFrame() {
        let url = checkoutRoot().appendingPathComponent("Ledger/Features/Today/MonthReelView.swift")
        let source = readSource(url)
        XCTAssertFalse(source.isEmpty)
        XCTAssertTrue(source.contains("Canvas {"), "胶片齿孔应用零固有宽度 Canvas 绘制，防固定 HStack 撑宽首页")
        XCTAssertFalse(source.contains("ForEach(0..<30"), "禁止再用 30 个固定 8pt 齿孔的 HStack 撑宽父容器（run 588 首页左移根因）")
        XCTAssertTrue(source.contains(".frame(maxWidth: .infinity)"))
    }

    func testThemeSurfaceNamesStillMatchSkinPalettes() {
        for skin in ThemeSkin.allCases {
            withSkinAndAccent(skin, accentHex: skin.defaultAccentHex) {
                let expected = UIColor(hex: skin.lightPalette.subtle)
                let actual = resolved(Theme.subtleBackground, style: .light)
                XCTAssertEqual(actual.contrastRatio(against: expected), 1.0, accuracy: 0.001, "\(skin.displayName) subtleBackground 应读取当前皮肤 token")
            }
        }
    }

    func testLilacSkinLegacyRawValueMappingAndAccentHueSeparation() {
        XCTAssertEqual(ThemeSkin.resolved(rawValue: "slateMist"), .lilacMist)
        XCTAssertEqual(ThemeSkin.resolved(rawValue: "lilacMist"), .lilacMist)
        XCTAssertEqual(ThemeSkin.resolved(rawValue: nil), Theme.defaultSkin)
        XCTAssertEqual(ThemeSkin.resolved(rawValue: "unknown"), Theme.defaultSkin)
        XCTAssertEqual(ThemeSkin.allCases.count, 4)
        XCTAssertTrue(ThemeSkin.allCases.contains(.lilacMist))
        XCTAssertFalse(ThemeSkin.allCases.contains { $0.rawValue == "slateMist" })

        withSkinAndAccent(.lilacMist, accentHex: ThemeSkin.lilacMist.defaultAccentHex) {
            UserDefaults.standard.set("slateMist", forKey: Theme.skinIDKey)
            XCTAssertEqual(Theme.skin, .lilacMist, "UserDefaults 里遗留旧皮肤 rawValue 时 Theme.skin 应解析到暮山紫")
        }

        let lilac = UIColor(hexString: ThemeSkin.lilacMist.defaultAccentHex)
        let silver = UIColor(hexString: ThemeSkin.silverSky.defaultAccentHex)
        var lilacHue: CGFloat = 0
        var lilacSat: CGFloat = 0
        var lilacBri: CGFloat = 0
        var lilacAlpha: CGFloat = 0
        var silverHue: CGFloat = 0
        var silverSat: CGFloat = 0
        var silverBri: CGFloat = 0
        var silverAlpha: CGFloat = 0
        XCTAssertTrue(lilac.getHue(&lilacHue, saturation: &lilacSat, brightness: &lilacBri, alpha: &lilacAlpha))
        XCTAssertTrue(silver.getHue(&silverHue, saturation: &silverSat, brightness: &silverBri, alpha: &silverAlpha))
        XCTAssertGreaterThanOrEqual(abs(lilacHue - silverHue), 0.12, "暮山紫与天空蓝默认强调色色相差应 ≥0.12，一眼分清")
        XCTAssertGreaterThanOrEqual(silverSat, 0.6, "天空蓝默认强调色饱和度应 ≥0.6，鲜亮不发灰")

        for hex in [ThemeSkin.lilacMist.defaultAccentHex, ThemeSkin.silverSky.defaultAccentHex] {
            let solid = UIColor(hexString: hex)
                .adjustedForContrast(against: .white, minimumRatio: 4.6, lighter: false)
                .darkened(by: 0.02)
            XCTAssertGreaterThanOrEqual(solid.contrastRatio(against: .white), 4.5, "皮肤默认强调色实心按钮白字对比应 ≥4.5")
        }
    }

    func testHeroBorderAndHeroCardPaperBoundaryTokens() {
        for skin in ThemeSkin.allCases {
            withSkinAndAccent(skin, accentHex: skin.defaultAccentHex) {
                for style in [UIUserInterfaceStyle.light, .dark] {
                    let mode = style == .dark ? "深色" : "浅色"
                    let context = "\(skin.displayName) \(mode)"
                    XCTAssertGreaterThanOrEqual(contrast(Theme.heroBorder, Theme.cardBackground, style: style), 1.25, "\(context) heroBorder 与卡片底对比不足 1.25")
                    XCTAssertGreaterThanOrEqual(contrast(Theme.cardBackground, Theme.pageBackground, style: style), 1.05, "\(context) cardBackground 与 pageBackground 对比不足 1.05")
                    let palette = skin.palette(dark: style == .dark)
                    let expected = UIColor(hex: palette.heroBorder)
                    let actual = resolved(Theme.heroBorder, style: style)
                    XCTAssertEqual(actual.contrastRatio(against: expected), 1.0, accuracy: 0.001, "\(context) heroBorder 应读取当前皮肤 heroBorder token")
                }
            }
        }

        let source = readSource(checkoutRoot().appendingPathComponent("Ledger/Core/Theme.swift"))
        XCTAssertTrue(source.contains("Theme.heroBorder"), "Theme.swift 的 HeroCard 必须使用 Theme.heroBorder 细描边")
        if let heroRange = source.range(of: "struct HeroCard<Content: View>: View") {
            let tail = String(source[heroRange.lowerBound...])
            XCTAssertTrue(tail.contains("Theme.cardBackground"), "HeroCard 应使用纸面实底 cardBackground")
            XCTAssertTrue(tail.contains("Theme.Spacing.l"), "HeroCard 应有 16pt 四边内边距")
        } else {
            XCTFail("未找到 HeroCard 定义")
        }
    }

    func testSharedSegmentedControlAndMetricStripAndPushHeaderContracts() {
        let segSource = readSource(checkoutRoot().appendingPathComponent("Ledger/Core/LedgerSegmentedControl.swift"))
        XCTAssertFalse(segSource.isEmpty)
        XCTAssertTrue(segSource.contains("subtleBackground"), "分段轨道应使用 subtleBackground")
        XCTAssertTrue(segSource.contains("cardBackground"), "分段选中块应使用纸面实底 cardBackground")
        XCTAssertTrue(segSource.contains("matchedGeometryEffect"), "分段选中块应有 matchedGeometryEffect 滑动动画")
        XCTAssertTrue(segSource.contains("Theme.Motion.resolved"), "分段动画应兼容减少动态效果")
        XCTAssertTrue(segSource.contains("struct LedgerSegmentedOption<Value: Hashable>: Identifiable"))
        XCTAssertTrue(segSource.contains("struct LedgerSegmentedControl<Value: Hashable>: View"))
        XCTAssertFalse(segSource.contains("Haptics."), "分段控件内部不直接震动，统一由调用方在 onSelect 里决定")

        let stripSource = readSource(checkoutRoot().appendingPathComponent("Ledger/Core/LedgerMetricStrip.swift"))
        XCTAssertFalse(stripSource.isEmpty)
        XCTAssertTrue(stripSource.contains("Theme.Spacing.s"), "指标带应使用 Theme.Spacing.s 上下内边距")
        XCTAssertTrue(stripSource.contains("smallStrong"), "指标带标题应使用 smallStrong")
        XCTAssertTrue(stripSource.contains("struct LedgerMetricStrip: View"))
        XCTAssertTrue(stripSource.contains("init(leftTitle: String, leftValue: String, rightTitle: String, rightValue: String)"))
        XCTAssertTrue(stripSource.contains("LedgerHairline(axis: .vertical"))

        let headerSource = readSource(checkoutRoot().appendingPathComponent("Ledger/Core/LedgerPushHeader.swift"))
        XCTAssertFalse(headerSource.isEmpty)
        XCTAssertTrue(headerSource.contains("Theme.pageBackground"), "纸面顶栏应用 pageBackground 实底")
        XCTAssertTrue(headerSource.contains("enum LedgerHeaderMode"))
        XCTAssertTrue(headerSource.contains("case push"))
        XCTAssertTrue(headerSource.contains("case sheet"))
        XCTAssertTrue(headerSource.contains("func ledgerHeaderCapsule(tint: Color = Theme.accent, enabled: Bool = true) -> some View"))
        XCTAssertTrue(headerSource.contains("width: 44, height: 44"), "纸面顶栏左钮热区应为 44×44")
        XCTAssertTrue(headerSource.contains("isHeader"))
    }
}
