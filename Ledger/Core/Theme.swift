import SwiftUI
import UIKit
import Combine

/// 2.0 多配色皮肤（换 token 与数字气质，不换布局骨架；用户拍板首版 4 套）。
enum ThemeSkin: String, CaseIterable, Identifiable, Hashable {
    case warmLatte
    case pinePaper
    case silverSky
    case lilacMist

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .warmLatte: return "暖陶咖 · 奶油暖纸"
        case .pinePaper: return "松墨绿 · 清玉浅纸"
        case .silverSky: return "天空蓝 · 冷银细线"
        case .lilacMist: return "暮山紫 · 柔烟紫纸"
        }
    }

    var subtitle: String {
        switch self {
        case .warmLatte: return "奶油暖纸配陶土焦糖，温润高级"
        case .pinePaper: return "清玉白底配松墨绿，清冷通透"
        case .silverSky: return "冷银细线配钴蓝，理性清澈"
        case .lilacMist: return "暖烟暮紫纸底，柔和耐看"
        }
    }

    var defaultAccentHex: String {
        switch self {
        case .warmLatte: return "8A4F2C"
        case .pinePaper: return "2C5142"
        case .silverSky: return "1478D4"
        case .lilacMist: return "864478"
        }
    }

    var heroWeight: Font.Weight {
        switch self {
        case .pinePaper, .lilacMist: return .semibold
        case .silverSky, .warmLatte: return .medium
        }
    }

    var numberDesign: Font.Design {
        switch self {
        case .silverSky, .lilacMist: return .rounded
        case .pinePaper, .warmLatte: return .default
        }
    }

    /// 兼容旧版本地存储：历史 `slateMist` 统一映射到 `lilacMist`，未知或空值回落默认皮肤。
    static func resolved(rawValue: String?) -> ThemeSkin {
        if rawValue == "slateMist" { return .lilacMist }
        return ThemeSkin(rawValue: rawValue ?? "") ?? Theme.defaultSkin
    }

    struct Palette {
        let page: UInt32
        let card: UInt32
        let subtle: UInt32
        let tab: UInt32
        let hero: UInt32
        let hairline: UInt32
        let borderStrong: UInt32
        let control: UInt32
        let textSecondary: UInt32
        let textTertiary: UInt32
        let heroBorder: UInt32
    }

    var lightPalette: Palette {
        switch self {
        case .warmLatte:
            return Palette(page: 0xF6EFE6, card: 0xFFFCF7, subtle: 0xEBE0D1, tab: 0xFCF8F2, hero: 0xF2E5D2, hairline: 0xE4D7C5, borderStrong: 0xCEBDA6, control: 0xFFFCF7, textSecondary: 0x59493A, textTertiary: 0x685847, heroBorder: 0xD8C5AC)
        case .pinePaper:
            return Palette(page: 0xF1F6F3, card: 0xFFFFFF, subtle: 0xE1ECE6, tab: 0xF9FCFA, hero: 0xE6F1EB, hairline: 0xD8E6DD, borderStrong: 0xB8D0C1, control: 0xFFFFFF, textSecondary: 0x46584D, textTertiary: 0x55665C, heroBorder: 0xB4CEC0)
        case .silverSky:
            return Palette(page: 0xEFF4FA, card: 0xFFFFFF, subtle: 0xDFEAF7, tab: 0xF8FAFD, hero: 0xE3EFFD, hairline: 0xD5E2F0, borderStrong: 0xBACCE2, control: 0xFFFFFF, textSecondary: 0x485262, textTertiary: 0x576170, heroBorder: 0xB7CBE3)
        case .lilacMist:
            return Palette(page: 0xF7F3F8, card: 0xFFFFFF, subtle: 0xEFE4F0, tab: 0xFCFAFD, hero: 0xF4E9F5, hairline: 0xE9DCEB, borderStrong: 0xCFB8D2, control: 0xFFFFFF, textSecondary: 0x54425A, textTertiary: 0x625066, heroBorder: 0xCBB0D0)
        }
    }

    var darkPalette: Palette {
        switch self {
        case .warmLatte:
            return Palette(page: 0x17130F, card: 0x221C16, subtle: 0x312820, tab: 0x1D1813, hero: 0x2C231A, hairline: 0x3A3026, borderStrong: 0x544638, control: 0x221C16, textSecondary: 0xD0C2B0, textTertiary: 0xBFB09C, heroBorder: 0x63523F)
        case .pinePaper:
            return Palette(page: 0x111714, card: 0x19211D, subtle: 0x26312B, tab: 0x151B18, hero: 0x202C25, hairline: 0x2C3932, borderStrong: 0x3E5247, control: 0x19211D, textSecondary: 0xB7C5BC, textTertiary: 0xA8B7AE, heroBorder: 0x495F52)
        case .silverSky:
            return Palette(page: 0x0F131A, card: 0x171D27, subtle: 0x242D3B, tab: 0x131822, hero: 0x1F2B3D, hairline: 0x2B3647, borderStrong: 0x3E4F66, control: 0x171D27, textSecondary: 0xBEC8D6, textTertiary: 0xAFBACB, heroBorder: 0x46638A)
        case .lilacMist:
            return Palette(page: 0x161118, card: 0x211925, subtle: 0x312535, tab: 0x1B141E, hero: 0x2C202F, hairline: 0x3D2E43, borderStrong: 0x5C4565, control: 0x211925, textSecondary: 0xD3C4D8, textTertiary: 0xC2B0C9, heroBorder: 0x684E73)
        }
    }

    func palette(dark: Bool) -> Palette { dark ? darkPalette : lightPalette }
}

/// 视觉 token：颜色、间距、圆角、字号、动效。
/// 2.0 结构铁律（防 1.0.585 DEF-23–26 复发）：
/// 1. 严禁 `.shadow` 画底唇或给整棵子视图投影——文字零重影，卡片单层细边 + 明度分层；
/// 2. 严禁 `.overlay` 裸 `Divider`——分隔线统一用 `LedgerHairline`（显式横/竖 `Rectangle`）；
/// 3. 轨道面 `subtleBackground` 与页底/卡底对比 ≥1.10，选中浅底 `accentSoft` 与卡片/底栏底对比 ≥1.12 且其上文字 ≥4.6。
enum Theme {
    /// 强调色与皮肤存储键（UserDefaults / AppStorage 共用）
    static let accentHexKey = "ui.accentHex"
    static let skinIDKey = "ui.skinID"
    static let defaultAccentHex = "8A4F2C"
    static let defaultSkin: ThemeSkin = .warmLatte

    static var skin: ThemeSkin {
        ThemeSkin.resolved(rawValue: UserDefaults.standard.string(forKey: skinIDKey))
    }

    static var skins: [ThemeSkin] { ThemeSkin.allCases }

    static var skinHeroWeight: Font.Weight { skin.heroWeight }
    static var skinNumberDesign: Font.Design { skin.numberDesign }

    /// 当前强调色（跟随设置；自动对当前皮肤最深/最亮表面校正到 ≥4.6 对比度）。
    static var accentHex: String {
        let raw = UserDefaults.standard.string(forKey: accentHexKey) ?? defaultAccentHex
        return raw.isEmpty ? defaultAccentHex : raw
    }

    static var accent: Color {
        let hex = accentHex
        return Color(uiColor: UIColor { traits in
            resolvedAccentUIColor(hexString: hex, traits: traits)
        })
    }

    /// 品牌浅底（选中胶囊 / 选中分类格底）：
    /// 从校正后的前景强调色按浓度混入卡片底，在满足前景 ≥4.6 的前提下取最浓可见色阶，
    /// 并硬性要求它与卡片底、底栏底对比均 ≥1.12——从根上消灭「accentSoft 近白发糊」。
    static var accentSoft: Color {
        let hex = accentHex
        return Color(uiColor: UIColor { traits in
            let dark = traits.userInterfaceStyle == .dark
            let palette = skin.palette(dark: dark)
            let card = UIColor(hex: palette.card)
            let tab = UIColor(hex: palette.tab)
            let fg = resolvedAccentUIColor(hexString: hex, traits: traits)
            let start = dark ? 38 : 30
            for i in stride(from: start, through: 5, by: -1) {
                let candidate = card.mixed(with: fg, fraction: CGFloat(i) / 100.0)
                if fg.contrastRatio(against: candidate) >= 4.6,
                   candidate.contrastRatio(against: card) >= 1.12,
                   candidate.contrastRatio(against: tab) >= 1.12 {
                    return candidate
                }
            }
            return card.mixed(with: fg, fraction: dark ? 0.16 : 0.12)
        })
    }

    private static func resolvedAccentUIColor(hexString: String, traits: UITraitCollection) -> UIColor {
        let dark = traits.userInterfaceStyle == .dark
        let palette = skin.palette(dark: dark)
        let surfaces = [palette.page, palette.card, palette.subtle, palette.tab, palette.hero].map { UIColor(hex: $0) }
        // 深色文字最怕最深底，浅色文字最怕最亮底：只对最坏表面做校正即可保证全部表面达标。
        let worst = surfaces.sorted { lhs, rhs in
            dark ? lhs.relativeLuminance() > rhs.relativeLuminance() : lhs.relativeLuminance() < rhs.relativeLuminance()
        }.first ?? UIColor(hex: palette.card)
        let base = UIColor(hexString: hexString)
        return base.adjustedForContrast(against: worst, minimumRatio: 4.6, lighter: dark)
    }

    private static func skinDynamicColor(_ keyPath: KeyPath<ThemeSkin.Palette, UInt32>) -> Color {
        Color(uiColor: UIColor { traits in
            let dark = traits.userInterfaceStyle == .dark
            let palette = skin.palette(dark: dark)
            return UIColor(hex: palette[keyPath: keyPath])
        })
    }

    private static func semanticColor(lightHex: UInt32, darkHex: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let dark = traits.userInterfaceStyle == .dark
            let palette = skin.palette(dark: dark)
            let surfaces = [palette.page, palette.card, palette.subtle, palette.tab, palette.hero].map { UIColor(hex: $0) }
            let worst = surfaces.sorted { lhs, rhs in
                dark ? lhs.relativeLuminance() > rhs.relativeLuminance() : lhs.relativeLuminance() < rhs.relativeLuminance()
            }.first ?? UIColor(hex: palette.card)
            let base = UIColor(hex: dark ? darkHex : lightHex)
            return base.adjustedForContrast(against: worst, minimumRatio: 4.6, lighter: dark)
        })
    }

    static var income: Color { semanticColor(lightHex: 0x197A50, darkHex: 0x4CD38C) }
    static var warning: Color { semanticColor(lightHex: 0xBE400B, darkHex: 0xFF9E64) }
    static var danger: Color { semanticColor(lightHex: 0xD41F1F, darkHex: 0xFF6B6B) }
    static let transfer = Color.secondary

    // 中性表面 token（跟随当前皮肤 + 深浅色）
    static var pageBackground: Color { skinDynamicColor(\.page) }
    static var cardBackground: Color { skinDynamicColor(\.card) }
    static var subtleBackground: Color { skinDynamicColor(\.subtle) }
    static var heroSurface: Color { skinDynamicColor(\.hero) }
    static var controlBackground: Color { skinDynamicColor(\.control) }
    static var tabBarFill: Color { skinDynamicColor(\.tab) }
    static var keycapBackground: Color { skinDynamicColor(\.card) }
    static var hairline: Color { skinDynamicColor(\.hairline) }
    /// 兼容旧 token 名：grid / 分隔统一走 `hairline`。
    static var divider: Color { skinDynamicColor(\.hairline) }
    static var borderStrong: Color { skinDynamicColor(\.borderStrong) }
    static var heroBorder: Color { skinDynamicColor(\.heroBorder) }
    static var textSecondary: Color { skinDynamicColor(\.textSecondary) }
    static var textTertiary: Color { skinDynamicColor(\.textTertiary) }

    /// 清透柔彩数据色（与 `CategoryBarPalette` 同源前 6 色 + 2 个同明度补充色，供多系列图表使用）。
    static let dataColors: [Color] = [
        Color(hex: 0xEA6084), Color(hex: 0xF0904E), Color(hex: 0xF6D260), Color(hex: 0x54B496),
        Color(hex: 0x4284DE), Color(hex: 0x6C63D8), Color(hex: 0x5BB5C9), Color(hex: 0xE58FA5)
    ]

    /// 实心品牌色（保存按钮 / 中央记一笔键 / 品牌徽标底）：始终与白字保持 ≥4.5:1。
    static var accentSolid: Color {
        let base = UIColor(hexString: accentHex)
        return Color(uiColor: base.adjustedForContrast(against: .white, minimumRatio: 4.6, lighter: false).darkened(by: 0.02))
    }

    // 间距
    enum Spacing {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
    }

    // 圆角阶梯（保持 button=8 / card=12 守门测试不变）
    enum Radius {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let button: CGFloat = 8
        static let icon: CGFloat = 8
        static let card: CGFloat = 12
        static let hero: CGFloat = 12
        static let sheet: CGFloat = 16
        static let tabBar: CGFloat = 32
        static let tabPill: CGFloat = 14
    }

    /// 底部 5 槽自绘 Tab 栏与顶部工具栏布局常量。
    enum Layout {
        /// 底栏内容高度 64pt（中央「记一笔」圆钮 + 小字完整放下，不裁切）。
        static let tabBarHeight: CGFloat = 64
        static let toolbarControlHeight: CGFloat = 44
        static let fabBottomOffset: CGFloat = tabBarHeight + Theme.Spacing.l
        static let fabClearance: CGFloat = fabBottomOffset + 84
        static let tabBarClearance: CGFloat = 8
        static let topBarHeight: CGFloat = 56
        static let sectionSpacing: CGFloat = 14
        static let chevronButtonSize: CGFloat = 44
    }

    enum Fonts {
        static var amountXL: Font { Font.system(size: 38, weight: Theme.skinHeroWeight).monospacedDigit() }
        static var amountL: Font { Font.system(size: 30, weight: Theme.skinHeroWeight).monospacedDigit() }
        static let amountM = Font.system(.callout, weight: .semibold).monospacedDigit()
        static let amountS = Font.system(.footnote, weight: .medium).monospacedDigit()

        static let pageTitle = Font.system(.title, weight: .bold)
        static let pageSubtitle = Font.system(.footnote, weight: .regular)
        static let sectionTitle = Font.system(size: 18, weight: .semibold)
        static let cardTitle = Font.system(.callout, weight: .semibold)
        static let rowTitle = Font.system(.subheadline, weight: .regular)
        static let rowTitleStrong = Font.system(.subheadline, weight: .semibold)
        static let callout = Font.system(size: 14, weight: .regular)
        static let footnote = Font.system(.footnote, weight: .regular)
        static let footnoteStrong = Font.system(.footnote, weight: .semibold)
        static let micro = Font.system(.caption2, weight: .medium)
        static let small = Font.system(.caption, weight: .regular)
        static let smallStrong = Font.system(.caption, weight: .medium)
        /// FreeGrid 式 kicker 小标签（搭配大写/拉字距使用）
        static let kicker = Font.system(size: 11, weight: .medium, design: .monospaced)

        static func amount(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
            .system(size: size, weight: weight).monospacedDigit()
        }

        static let amountInput = Font.system(size: 48, weight: .bold)
        static let keypad = Font.system(size: 22, weight: .medium)
        static let sectionLabel = Font.system(.footnote, weight: .semibold)
        static let body = Font.system(.subheadline, weight: .regular)
        static let bodyStrong = Font.system(.subheadline, weight: .semibold)
    }

    /// 统一动效参数表（D8-d 白皮书：纯 SwiftUI spring / interpolatingSpring，全 iOS 18 原生）。
    enum Motion {
        static let standard = Animation.easeInOut(duration: 0.22)
        static let quick = Animation.easeOut(duration: 0.16)
        static let reveal = Animation.spring(response: 0.42, dampingFraction: 0.86)
        static let selection = Animation.spring(response: 0.32, dampingFraction: 0.85)
        static let numericReveal = Animation.timingCurve(0.2, 0, 0, 1, duration: 0.4)
        static let press = Animation.easeOut(duration: 0.12)

        /// 日常切换 / 底栏胶囊 / 卡片展开：0.32 / 0.85，干脆不来回弹。
        static let springStandard = Animation.spring(response: 0.32, dampingFraction: 0.85)
        /// 记一笔支出/收入/转账胶囊：0.30 / 0.82。
        static let springKind = Animation.spring(response: 0.30, dampingFraction: 0.82)
        /// 面板与区块入场：0.44 / 0.88。
        static let springEnter = Animation.spring(response: 0.44, dampingFraction: 0.88)
        /// Month Reel 与 Hero 横滑松手吸附：刚度 230 / 阻尼 24，落点干脆。
        static let snapReel = Animation.interpolatingSpring(stiffness: 230, damping: 24)
        /// 金额数字滚动：与 springStandard 一致（由 `value:` 数值变化触发）。
        static var numericRoll: Animation { springStandard }

        static func resolved(_ animation: Animation?, reduceMotion: Bool) -> Animation? {
            reduceMotion ? nil : animation
        }
    }

    struct Preset: Identifiable, Hashable {
        let id: String
        let name: String
        let hex: UInt32
    }

    static let presets: [Preset] = [
        Preset(id: "pine", name: "墨绿", hex: 0x2F4A40),
        Preset(id: "sage", name: "苔绿", hex: 0x526B60),
        Preset(id: "mist", name: "雾蓝", hex: 0x5B7C99),
        Preset(id: "bean", name: "豆绿", hex: 0x1F6F5C),
        Preset(id: "latte", name: "奶咖", hex: 0x9C7B5B),
        Preset(id: "ink", name: "墨黑", hex: 0x2B2B2E),
        Preset(id: "sakura", name: "樱粉", hex: 0xC98A9B),
        Preset(id: "lemon", name: "柠檬", hex: 0xB8952E)
    ]

    static func chartPalette(_ count: Int) -> [Color] {
        guard count > 0 else { return [] }
        if count <= dataColors.count { return Array(dataColors.prefix(count)) }
        let base = UIColor(hexString: accentHex)
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        guard base.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
            return Array(repeating: accent, count: count)
        }

        let goldenAngle: CGFloat = 0.618
        return (0..<count).map { index in
            let newHue = (hue + CGFloat(index) * goldenAngle).truncatingRemainder(dividingBy: 1)
            let ui = UIColor { traits in
                let dark = traits.userInterfaceStyle == .dark
                let even = index % 2 == 0
                let saturation: CGFloat = dark ? (even ? 0.56 : 0.72) : (even ? 0.62 : 0.44)
                let brightness: CGFloat = dark ? (even ? 0.94 : 0.72) : (even ? 0.70 : 0.54)
                return UIColor(hue: newHue, saturation: saturation, brightness: brightness, alpha: 1)
            }
            return Color(uiColor: ui)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }

    init(hexString: String) {
        let cleaned = hexString.replacingOccurrences(of: "#", with: "")
        let fallback = UInt32(Theme.defaultAccentHex, radix: 16) ?? 0x2F4A40
        let value = UInt32(cleaned, radix: 16) ?? fallback
        self.init(hex: value)
    }

    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1
        )
    }

    convenience init(hexString: String) {
        let cleaned = hexString.replacingOccurrences(of: "#", with: "")
        let fallback = UInt32(Theme.defaultAccentHex, radix: 16) ?? 0x2F4A40
        self.init(hex: UInt32(cleaned, radix: 16) ?? fallback)
    }

    func lightened(by amount: CGFloat) -> UIColor {
        mixed(with: .white, fraction: amount)
    }

    func darkened(by amount: CGFloat) -> UIColor {
        mixed(with: .black, fraction: amount)
    }

    /// 在线性 sRGB 通道把 `fraction` 比例的 `other` 混入 `self`。
    func mixed(with other: UIColor, fraction amount: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        guard getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
              other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else { return self }
        let t = min(max(amount, 0), 1)
        return UIColor(
            red: r1 + (r2 - r1) * t,
            green: g1 + (g2 - g1) * t,
            blue: b1 + (b2 - b1) * t,
            alpha: a1 + (a2 - a1) * t
        )
    }

    func relativeLuminance() -> CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return 0 }
        func channel(_ value: CGFloat) -> CGFloat {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    func contrastRatio(against other: UIColor) -> CGFloat {
        let a = relativeLuminance()
        let b = other.relativeLuminance()
        let lighter = max(a, b)
        let darker = min(a, b)
        return (lighter + 0.05) / (darker + 0.05)
    }

    func adjustedForContrast(against background: UIColor, minimumRatio: CGFloat, lighter: Bool) -> UIColor {
        if contrastRatio(against: background) >= minimumRatio { return self }
        var step: CGFloat = 0.02
        while step <= 1.0001 {
            let candidate = lighter ? lightened(by: min(step, 1)) : darkened(by: min(step, 1))
            if candidate.contrastRatio(against: background) >= minimumRatio { return candidate }
            step += 0.02
        }
        return lighter ? .white : .black
    }
}

// MARK: - 显式方向分隔线（取代 SwiftUI `Divider`，从结构上杜绝 DEF-23 竖线病）

/// 显式横/竖分隔线：本质是 `Rectangle`，不依赖容器轴向推断，永远不会变成「居中的竖线」。
struct LedgerHairline: View {
    var axis: Axis = .horizontal
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    var length: CGFloat? = nil
    var color: Color = Theme.divider

    var body: some View {
        switch axis {
        case .horizontal:
            Rectangle()
                .fill(color)
                .frame(maxWidth: .infinity)
                .frame(height: 0.5)
                .padding(.leading, leading)
                .padding(.trailing, trailing)
                .accessibilityHidden(true)
        case .vertical:
            Rectangle()
                .fill(color)
                .frame(width: 0.5)
                .frame(height: length ?? 20)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - 统一样式（零阴影、零底唇、单层细边）

extension View {
    /// 全 App 唯一卡片容器：干净卡片面 + 单层 0.5pt 细线，靠明度差分层，绝无 `.shadow` 文字重影与双层毛边。
    func cardStyle(radius: CGFloat = Theme.Radius.card, padding: CGFloat? = nil) -> some View {
        modifier(CardStyleModifier(radius: radius, padding: padding))
    }

    /// 键帽 / 拇指区按钮：2.0 平面键帽（纸面 + 单层细边，无 3px 底唇、无文字重影）。
    func keycapStyle() -> some View {
        modifier(KeycapStyleModifier())
    }

    /// 2.0 起废除主 CTA 的 3px 底唇投影（保留方法签名兼容既有调用点）：主按钮靠 `accentSolid` 实色填充 + 白字表达层级。
    func primaryActionLip(enabled: Bool = true) -> some View {
        self
    }

    func toolbarCapsuleLabel() -> some View {
        modifier(ToolbarCapsuleLabel())
    }

    func toolbarCapsuleStyle() -> some View {
        modifier(ToolbarCapsuleStyle())
    }

    func ledgerTabBarClearance() -> some View {
        safeAreaPadding(.bottom, Theme.Spacing.l)
    }

    func ledgerListMargins() -> some View {
        contentMargins(.horizontal, Theme.Spacing.l, for: .scrollContent)
    }
}

private struct CardStyleModifier: ViewModifier {
    let radius: CGFloat
    let padding: CGFloat?

    func body(content: Content) -> some View {
        content
            .padding(padding ?? 0)
            .background(
                Theme.cardBackground,
                in: RoundedRectangle(cornerRadius: radius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }
}

private struct KeycapStyleModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Theme.keycapBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

private struct ToolbarCapsuleStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 4)
            .frame(height: Theme.Layout.toolbarControlHeight)
            .background(Theme.controlBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
    }
}

/// 内容区标题：主标题、辅助说明与可选右侧入口保持同一基线。
struct LedgerSectionHeader: View {
    let title: String
    var detail: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(Theme.Fonts.sectionTitle)
            Spacer()
            if let detail {
                Text(detail)
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
    }
}

/// 统一页面顶栏：左标题 + 可选副标题，右侧放一个 44pt 圆形图标按钮（或等价入口）。
struct LedgerPageHeader<Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let subtitle: String?
    let trailing: Trailing

    init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Theme.Fonts.pageTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Theme.Fonts.pageSubtitle)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(dynamicTypeSize >= .xxLarge ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Theme.Spacing.s)
            trailing
        }
        .frame(minHeight: 52)
    }
}

/// 全 App 唯一的顶栏/角标圆形图标按钮：44×44、实色底单层细边、图标用主文字色（中性，不再到处 accent 染色）。
struct LedgerIconButton: View {
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .background(Theme.controlBackground, in: Circle())
                .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }
}

/// 2.0 主卡外壳：纸面实底 + 单层清晰 heroBorder 细描边，零阴影
struct HeroCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(Theme.Spacing.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.cardBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.hero, style: .continuous)
                    .strokeBorder(Theme.heroBorder, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

struct HeroCardHeader: View {
    let eyebrow: String
    let trailing: String

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.s) {
            Text(eyebrow)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: Theme.Spacing.s)
            if !trailing.isEmpty {
                Text(trailing)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
        }
        .font(Theme.Fonts.footnoteStrong)
    }
}

/// 主卡大金额：统一走 `LedgerNumericText`（Florin 整数大 `.00` 小灰 + 带值数字滚动）。
struct HeroAmountText: View {
    let text: String

    var body: some View {
        LedgerNumericText(formattedText: text, size: 38)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct HeroMetric: View {
    let title: String
    let value: String
    var valueColor: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Theme.Fonts.smallStrong)
                .foregroundStyle(Theme.textSecondary)
            Text(value)
                .font(Theme.Fonts.amountM)
                .monospacedDigit()
                .foregroundStyle(valueColor ?? Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.56)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LedgerIconBadge: View {
    let systemImage: String
    var tint: Color = Theme.accent
    var size: CGFloat = 42

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.40, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.icon, style: .continuous))
    }
}

struct PremiumEmptyState: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            LedgerIconBadge(systemImage: systemImage, tint: Theme.accent, size: 56)
            VStack(spacing: Theme.Spacing.s) {
                Text(title)
                    .font(Theme.Fonts.sectionTitle)
                    .foregroundStyle(.primary)
                Text(message)
                    .font(Theme.Fonts.footnote)
                    .foregroundStyle(Theme.textSecondary)
                    .lineSpacing(4)
                    .multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(Theme.Fonts.bodyStrong)
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 44)
                        .background(Theme.accentSoft, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("下一步操作")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Spacing.xl)
        .padding(.horizontal, Theme.Spacing.xl)
    }
}

struct LedgerEmptyRow: View {
    let text: String
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.vertical, Theme.Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LedgerBadge: View {
    let text: String
    var tint: Color = Theme.textSecondary

    var body: some View {
        Text(text)
            .font(Theme.Fonts.micro)
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

private struct ToolbarCapsuleLabel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

// MARK: - 二级页隐藏底部 Tab 栏（保留既有行为与可测试接口）

final class LedgerTabBarState: ObservableObject {
    @Published private(set) var hiddenTabs: Set<LedgerTab> = []
    private var tokens: [LedgerTab: Set<UUID>] = [:]
    private var pendingShow: [LedgerTab: UUID] = [:]
    private let showDelay: TimeInterval
    private let scheduleShow: (_ delay: TimeInterval, _ work: @escaping () -> Void) -> Void

    init(
        showDelay: TimeInterval = 0.15,
        scheduleShow: @escaping (_ delay: TimeInterval, _ work: @escaping () -> Void) -> Void = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    ) {
        self.showDelay = showDelay
        self.scheduleShow = scheduleShow
    }

    func enter(_ tab: LedgerTab, token: UUID) {
        pendingShow[tab] = nil
        var set = tokens[tab] ?? []
        set.insert(token)
        tokens[tab] = set
        if !hiddenTabs.contains(tab) {
            hiddenTabs.insert(tab)
        }
    }

    func revealIfAtRoot(_ tab: LedgerTab) {
        pendingShow[tab] = nil
        if tokens[tab]?.isEmpty ?? true {
            hiddenTabs.remove(tab)
        }
    }

    func leave(_ tab: LedgerTab, token: UUID) {
        tokens[tab]?.remove(token)
        guard (tokens[tab]?.isEmpty ?? true) else { return }
        let showToken = UUID()
        pendingShow[tab] = showToken
        scheduleShow(showDelay) { [weak self] in
            guard let self, self.pendingShow[tab] == showToken else { return }
            self.pendingShow[tab] = nil
            if self.tokens[tab]?.isEmpty ?? true {
                self.hiddenTabs.remove(tab)
            }
        }
    }

    /// 页面离开时的同步即时移除（不经过 asyncAfter 下一 RunLoop 延迟），供 Hider 的 onDisappear 使用；
    /// 保留原 `leave` 的调度语义不变以兼容既有状态机单测。栈内还有其它二级页 token 时不提前恢复。
    func leaveNow(_ tab: LedgerTab, token: UUID) {
        tokens[tab]?.remove(token)
        guard (tokens[tab]?.isEmpty ?? true) else { return }
        pendingShow[tab] = nil
        if hiddenTabs.contains(tab) {
            hiddenTabs.remove(tab)
        }
    }

    /// 当前是否有任意 push 详情页打开（供根层禁切页手势判断）。
    var hasAnyDetailOpen: Bool { !hiddenTabs.isEmpty }

    func isDetailOpen(on tab: LedgerTab) -> Bool { hiddenTabs.contains(tab) }
}

private struct LedgerTabBarStateKey: EnvironmentKey {
    static let defaultValue: LedgerTabBarState? = nil
}

private struct LedgerOwnerTabKey: EnvironmentKey {
    static let defaultValue: LedgerTab = .today
}

private struct LedgerIsActiveTabKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

extension EnvironmentValues {
    var ledgerIsActiveTab: Bool {
        get { self[LedgerIsActiveTabKey.self] }
        set { self[LedgerIsActiveTabKey.self] = newValue }
    }

    var ledgerTabBarState: LedgerTabBarState? {
        get { self[LedgerTabBarStateKey.self] }
        set { self[LedgerTabBarStateKey.self] = newValue }
    }

    var ledgerOwnerTab: LedgerTab {
        get { self[LedgerOwnerTabKey.self] }
        set { self[LedgerOwnerTabKey.self] = newValue }
    }
}

private struct LedgerTabBarFloatsOverContentKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var ledgerTabBarFloatsOverContent: Bool {
        get { self[LedgerTabBarFloatsOverContentKey.self] }
        set { self[LedgerTabBarFloatsOverContentKey.self] = newValue }
    }
}

private struct LedgerTabBarHider: ViewModifier {
    @Environment(\.ledgerTabBarState) private var state
    @Environment(\.ledgerOwnerTab) private var owner
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { state?.enter(owner, token: token) }
            .onDisappear { state?.leaveNow(owner, token: token) }
    }
}

private struct LedgerTabBarRootRevealer: ViewModifier {
    @Environment(\.ledgerTabBarState) private var state
    @Environment(\.ledgerOwnerTab) private var owner

    func body(content: Content) -> some View {
        content.onAppear { state?.revealIfAtRoot(owner) }
    }
}

extension View {
    func hidesLedgerTabBarOnPush() -> some View {
        modifier(LedgerTabBarHider())
    }

    func revealsLedgerTabBarOnRoot() -> some View {
        modifier(LedgerTabBarRootRevealer())
    }
}
