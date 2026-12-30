import XCTest
import SwiftUI
import UIKit
@testable import Ledger

/// 设计系统守门测试：主题色预设、品牌药丸底、二级/三级文字在浅色与深色下都要保持可读对比度。
/// 不测「好不好看」，只钉住客观可量化、回归时最容易悄悄坏掉的对比度底线。
final class DesignSystemTests: XCTestCase {

    private func resolved(_ color: Color, style: UIUserInterfaceStyle) -> UIColor {
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
    }

    private func contrast(_ a: Color, _ b: Color, style: UIUserInterfaceStyle) -> CGFloat {
        resolved(a, style: style).contrastRatio(against: resolved(b, style: style))
    }

    private func withAccent<T>(_ hex: String, _ body: () throws -> T) rethrows -> T {
        let defaults = UserDefaults.standard
        let previous = defaults.string(forKey: Theme.accentHexKey)
        defaults.set(hex, forKey: Theme.accentHexKey)
        defer {
            if let previous {
                defaults.set(previous, forKey: Theme.accentHexKey)
            } else {
                defaults.removeObject(forKey: Theme.accentHexKey)
            }
        }
        return try body()
    }

    func testEveryAccentPresetKeepsTextContrastOnSurfaces() {
        for preset in Theme.presets {
            let hex = String(format: "%06X", preset.hex)
            withAccent(hex) {
                for style in [UIUserInterfaceStyle.light, .dark] {
                    let mode = style == .dark ? "深色" : "浅色"
                    XCTAssertGreaterThanOrEqual(
                        contrast(Theme.accent, Theme.cardBackground, style: style),
                        4.5,
                        "\(preset.name)（\(mode)）强调色在卡片底上对比度不足"
                    )
                    XCTAssertGreaterThanOrEqual(
                        contrast(Theme.accent, Theme.heroSurface, style: style),
                        4.5,
                        "\(preset.name)（\(mode)）强调色在主卡底上对比度不足"
                    )
                    XCTAssertGreaterThanOrEqual(
                        contrast(Theme.accent, Theme.accentSoft, style: style),
                        4.5,
                        "\(preset.name)（\(mode)）品牌药丸文字对比度不足"
                    )
                    XCTAssertGreaterThanOrEqual(
                        contrast(Theme.accentSolid, .white, style: style),
                        4.5,
                        "\(preset.name)（\(mode)）实心按钮白字对比度不足"
                    )
                }
            }
        }
    }

    func testSecondaryAndTertiaryTextStayReadableOnAllSurfaces() {
        let surfaces: [(String, Color)] = [
            ("页面底", Theme.pageBackground),
            ("卡片底", Theme.cardBackground),
            ("主卡底", Theme.heroSurface)
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            let mode = style == .dark ? "深色" : "浅色"
            for (name, surface) in surfaces {
                XCTAssertGreaterThanOrEqual(
                    contrast(Theme.textSecondary, surface, style: style),
                    4.5,
                    "\(mode)\(name)上的二级文字对比度不足"
                )
                XCTAssertGreaterThanOrEqual(
                    contrast(Theme.textTertiary, surface, style: style),
                    4.5,
                    "\(mode)\(name)上的三级文字对比度不足"
                )
            }
        }
    }

    func testLightTertiaryTextKeepsMarginOnHeroSurface() {
        // 2026-12-21 复审 P2-05：浅色三级文字在主卡底上不能只贴 4.50 压线，留出肉眼可见余量。
        XCTAssertGreaterThanOrEqual(
            contrast(Theme.textTertiary, Theme.heroSurface, style: .light),
            4.6,
            "浅色三级文字在主卡底上的对比度余量不足"
        )
    }

    func testSemanticColorsStayReadableOnAllSurfaces() {
        let colors: [(String, Color)] = [
            ("收入", Theme.income),
            ("警告", Theme.warning),
            ("危险", Theme.danger)
        ]
        let surfaces: [(String, Color)] = [
            ("页面底", Theme.pageBackground),
            ("卡片底", Theme.cardBackground),
            ("主卡底", Theme.heroSurface)
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            let mode = style == .dark ? "深色" : "浅色"
            for (colorName, color) in colors {
                for (surfaceName, surface) in surfaces {
                    XCTAssertGreaterThanOrEqual(
                        contrast(color, surface, style: style),
                        4.5,
                        "\(mode)\(surfaceName)上的\(colorName)语义色对比度不足"
                    )
                }
            }
        }
    }

    func testAccentSoftIsVisiblyTintedInLightMode() {
        // 药丸/选中行底色必须和纯白卡片底拉开可见差异，不能「校正」成近白。
        for preset in Theme.presets {
            let hex = String(format: "%06X", preset.hex)
            withAccent(hex) {
                XCTAssertGreaterThanOrEqual(
                    contrast(Theme.accentSoft, Theme.cardBackground, style: .light),
                    1.06,
                    "\(preset.name)（浅色）品牌浅底与卡片底几乎同色，选中态会看不出来"
                )
            }
        }
    }

    func testHeroSurfaceStaysDistinctFromPage() {
        // 浅色下主卡与页面底必须能分出层次，避免「卡片糊成一片」；深色下由细描边补足边界。
        let lightHero = resolved(Theme.heroSurface, style: .light)
        let lightPage = resolved(Theme.pageBackground, style: .light)
        XCTAssertGreaterThanOrEqual(lightHero.contrastRatio(against: lightPage), 1.03)
        let darkHero = resolved(Theme.heroSurface, style: .dark)
        let darkPage = resolved(Theme.pageBackground, style: .dark)
        XCTAssertGreaterThanOrEqual(darkHero.contrastRatio(against: darkPage), 1.08)
    }

    func testMotionTokensAreDisabledUnderReduceMotion() {
        XCTAssertNil(Theme.Motion.resolved(Theme.Motion.press, reduceMotion: true))
        XCTAssertNil(Theme.Motion.resolved(Theme.Motion.numericReveal, reduceMotion: true))
        XCTAssertNotNil(Theme.Motion.resolved(Theme.Motion.press, reduceMotion: false))
        XCTAssertNotNil(Theme.Motion.resolved(Theme.Motion.numericReveal, reduceMotion: false))
        XCTAssertEqual(Theme.Radius.button, 8)
        XCTAssertEqual(Theme.Radius.card, 12)
    }
}