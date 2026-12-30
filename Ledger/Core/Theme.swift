import SwiftUI
import UIKit
import Combine

/// 视觉 token：颜色、间距、圆角、字号。新代码与改动页优先引用这里的值，避免再散写系统蓝 / 9pt / 临时圆角。
enum Theme {
    /// 强调色存储键（UserDefaults / AppStorage 共用）
    static let accentHexKey = "ui.accentHex"
    static let defaultAccentHex = "2F4A40"

    /// 当前强调色（跟随设置；深色模式下自动提亮，保证在深色背景上可读）
    static var accentHex: String {
        UserDefaults.standard.string(forKey: accentHexKey) ?? defaultAccentHex
    }

    static var accent: Color {
        let hex = accentHex
        return Color(uiColor: UIColor { traits in
            let base = UIColor(hexString: hex)
            let dark = traits.userInterfaceStyle == .dark
            // 不论主题色预设是深墨绿还是浅柠檬，都保证与卡片/主卡底对比度 ≥4.5:1：
            // 明暗都按主卡底（浅 0xF0F1EE / 深 0x222624）校正，比卡片底更严格——深色主卡比卡片更亮，
            // 按它提亮后放到卡片和页面底上余量只会更大。
            return base.adjustedForContrast(
                against: UIColor(hex: dark ? 0x222624 : 0xF0F1EE),
                minimumRatio: 4.5,
                lighter: dark
            )
        })
    }

    /// 品牌浅底：Cookie 式薄荷/雾绿药丸底。
    /// 旧实现从 82% 向白提，深色主题色在浅底上很快就达标，结果药丸底被校正成近白、看不出选中。
    /// 现在先保留 10%（深色 22%）品牌色做可见的淡底，再按需逐级向白/黑微调，直到文字对比度 ≥4.5:1。
    static var accentSoft: Color {
        let hex = accentHex
        return Color(uiColor: UIColor { traits in
            let base = UIColor(hexString: hex)
            let dark = traits.userInterfaceStyle == .dark
            // 与 Theme.accent 使用同一校正基准（明暗均为主卡底），否则中明度预设（雾蓝/樱粉/柠檬）的药丸底会被迫推到近白。
            let reference = UIColor(hex: dark ? 0x222624 : 0xF0F1EE)
            let foreground = base.adjustedForContrast(against: reference, minimumRatio: 4.5, lighter: dark)
            var amount: CGFloat = dark ? 0.78 : 0.90
            while amount <= 1 {
                let candidate = dark ? base.darkened(by: amount) : base.lightened(by: amount)
                if foreground.contrastRatio(against: candidate) >= 4.5 { return candidate }
                amount += 0.02
            }
            return dark ? .black : .white
        })
    }

    // 语义色：明暗各一套，避免深色下过暗看不清。
    // 浅色收入绿 / 危险红在纸感主卡底（0xF0F1EE）上也必须 ≥4.5:1，已按 WCAG 实测压深；
    // textTertiary 额外留出余量（主卡底 4.64:1），不再贴着 4.50 压线。
    static let income = Color(light: 0x197A50, dark: 0x4CD38C)
    static let warning = Color(light: 0xBE400B, dark: 0xFF9E64)
    static let danger = Color(light: 0xD41F1F, dark: 0xFF6B6B)
    static let transfer = Color.secondary

    // 设计语言 v2（2026-12-24）：借鉴 Echo（Rust/Slint，开源）的「现代 · 精致 · 温暖 · 克制」并落到 token 层——
    // 暖灰中性色（不用纯白纯黑）、1px 细描边、更紧的圆角阶梯（4/6/8/12/16）、数据色固定 8 色、数字等宽。
    // 原则见 docs\38：一屏一个主角；强调色只给导航选中/主按钮/焦点/单系列图表；多系列图表只用固定数据色。
    /// 中性色（暖调）：页面底 / 卡片 / 次级面 / 描边 / 主次文字
    static let pageBackground = Color(light: 0xF7F5F2, dark: 0x161514)
    static let cardBackground = Color(light: 0xFFFFFF, dark: 0x201F1D)
    static let subtleBackground = Color(light: 0xF4F1ED, dark: 0x292725)
    static let divider = Color(light: 0xE9E5E0, dark: 0x33302D)
    /// 输入框 / 键盘键帽等可交互控件的强描边
    static let borderStrong = Color(light: 0xD9D3CC, dark: 0x45413D)
    /// 顶部摘要卡（HeroCard）底色：比页面底再深一档的暖灰，不抢数字
    static let heroSurface = Color(light: 0xF1EEE9, dark: 0x262422)
    /// 圆形工具按钮 / 输入框等独立控件底
    static let controlBackground = Color(light: 0xFFFFFF, dark: 0x201F1D)
    /// 正文之外的二级/三级文字：暖灰阶（都保证 ≥4.5:1），不再到处写 `.secondary` / `.opacity(...)`
    static let textSecondary = Color(light: 0x5F5A55, dark: 0xB5AFA8)
    static let textTertiary = Color(light: 0x6B6661, dark: 0x9A948D)

    /// 多系列图表用的固定数据色（8 色，柔和和谐；同一实体在所有页面同色）。
    /// 强调色只用于单系列图表，不参与多系列着色。
    static let dataColors: [Color] = [
        Color(hex: 0xF2894E), Color(hex: 0x4FB3A0), Color(hex: 0x5B9BE0), Color(hex: 0xE8B84A),
        Color(hex: 0xE58FA5), Color(hex: 0x8F86D9), Color(hex: 0x8DB872), Color(hex: 0xB9A089)
    ]

    /// 实心品牌色（保存按钮 / FAB / 品牌徽标底）。
    /// 始终与白字保持 ≥4.5:1；不直接使用 `Theme.accent`，避免深色模式下提亮后白字发糊。
    static var accentSolid: Color {
        let base = UIColor(hexString: accentHex)
        return Color(uiColor: base.adjustedForContrast(against: .white, minimumRatio: 4.5, lighter: false).darkened(by: 0.04))
    }

    /// 底部 Tab 栏底色：实底不透明，暖白/暖黑
    static var tabBarFill: Color {
        Color(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? 0x1B1A18 : 0xFAF8F5)
        })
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

    // 圆角阶梯（设计语言 v2，2026-12-24）：借鉴 Echo 的克制几何——卡片 12、控件 8、弹层 16、胶囊半高。
    // 全 App 只用这 6 档：xs 4（小标签/柱顶）、sm 6、md 8（输入框/按钮/分段内块）、
    // lg 12（卡片/主卡）、xl 16（弹层）、full（胶囊/开关）。不要再在页面里写 14/18/20/24/26 这类散值。
    enum Radius {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        /// 输入框、按钮、分段控件内块、方格图标
        static let button: CGFloat = 8
        static let icon: CGFloat = 8
        /// 全 App 卡片（cardStyle 默认值）与主卡 HeroCard 同一档
        static let card: CGFloat = 12
        static let hero: CGFloat = 12
        /// 底部/居中弹层
        static let sheet: CGFloat = 16
        /// 悬浮 Tab 栏容器：高度 60 的一半，正胶囊
        static let tabBar: CGFloat = 30
    }

    /// 底部自定义 Tab 栏、顶部工具栏与悬浮按钮共用布局常量，避免各处零散取值。
    enum Layout {
        /// 底部栏内容高度 60 + 8pt 呼吸。
        static let tabBarHeight: CGFloat = 60
        /// 顶部工具栏胶囊高度，左侧周期控件与右侧操作组保持一致（44pt 满足最小点击热区）。
        static let toolbarControlHeight: CGFloat = 44
        /// 悬浮按钮底边到屏幕底部的距离。
        /// `safeAreaInset` 只压缩滚动内容的安全区，页面本身仍铺到屏幕底部，所以这里必须显式叠加 Tab 栏高度。
        static let fabBottomOffset: CGFloat = tabBarHeight + Theme.Spacing.l
        /// 列表底部留白：按钮底边 + 按钮 56 + 28 呼吸，保证最后一笔流水不被按钮压住。
        static let fabClearance: CGFloat = fabBottomOffset + 84
        /// 页面底部避让：Tab 栏下方 8pt 呼吸（高度由系统安全区与 safeAreaInset 承担）。
        ///
        /// `safeAreaInset` 只压缩滚动安全区，页面本身仍铺到屏幕底部，列表最后一行会贴在玻璃栏下沿，
        /// 看起来就是「被 Tab 栏挡住」。所有列表页统一补这段，不要在单页里各写一个数字。
        static let tabBarClearance: CGFloat = 8
        /// 自定义顶部工具栏高度（明细页/统计页共用）
        static let topBarHeight: CGFloat = 56
        /// 分组间距（List sectionSpacing 统一值）
        static let sectionSpacing: CGFloat = 14
        /// 周期切换左右箭头按钮（44pt 最小热区）
        static let chevronButtonSize: CGFloat = 44
    }

    /// 字号规范：全 App 只用这一套阶梯（11/12/13/14/15/16/18/28/38/48），
    /// 金额用系统默认字形的粗体 + 等宽数字，克制、清楚，不再混用圆体/系统体与 9–36 的散值。
    enum Fonts {
        /// 主卡超大金额：净资产、本月结余、本期支出（等宽数字，滚动/刷新时不跳宽）
        static let amountXL = Font.system(size: 38, weight: .bold).monospacedDigit()
        /// 卡片主金额
        static let amountL = Font.system(size: 30, weight: .bold).monospacedDigit()
        /// 列表/明细金额（callout 16pt，随 Dynamic Type 缩放，等宽数字）
        static let amountM = Font.system(.callout, weight: .semibold).monospacedDigit()
        /// 辅助金额（footnote 13pt，随 Dynamic Type 缩放）
        static let amountS = Font.system(.footnote, weight: .medium).monospacedDigit()

        /// 页面大标题（今天 / 统计 / 资产 / 设置）：title 28pt，与旧固定字号同尺寸，随 Dynamic Type 缩放
        static let pageTitle = Font.system(.title, weight: .bold)
        /// 页面标题下的一行说明：footnote 13pt
        static let pageSubtitle = Font.system(.footnote, weight: .regular)
        /// 卡片内大分区标题（保持 18pt，作为视觉锚点不随正文无限放大）
        static let sectionTitle = Font.system(size: 18, weight: .semibold)
        /// 卡片/区块小标题：callout 16pt semibold
        static let cardTitle = Font.system(.callout, weight: .semibold)
        /// 列表主文字：subheadline 15pt
        static let rowTitle = Font.system(.subheadline, weight: .regular)
        /// 列表主文字强调：subheadline 15pt semibold
        static let rowTitleStrong = Font.system(.subheadline, weight: .semibold)
        /// 14pt 辅助正文（输入框、按钮，保持固定，避免主按钮在特大字号下换行）
        static let callout = Font.system(size: 14, weight: .regular)
        /// 注释正文：footnote 13pt
        static let footnote = Font.system(.footnote, weight: .regular)
        /// 注释强调：footnote 13pt semibold
        static let footnoteStrong = Font.system(.footnote, weight: .semibold)
        /// 最小辅助字：caption2 11pt medium
        static let micro = Font.system(.caption2, weight: .medium)
        /// 辅助字：caption 12pt
        static let small = Font.system(.caption, weight: .regular)
        /// 小标签/说明：caption 12pt medium
        static let smallStrong = Font.system(.caption, weight: .medium)

        /// 自定义金额字号（次级页面沿用，统一系统字形）
        static func amount(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
            .system(size: size, weight: weight).monospacedDigit()
        }

        /// 金额输入框（记一笔）
        static let amountInput = Font.system(size: 48, weight: .bold)
        /// 数字键盘按键
        static let keypad = Font.system(size: 22, weight: .medium)
        /// 页内小分组标签（记一笔的「常用 / 全部」）；分区小标题统一复用它：footnote 13pt semibold
        static let sectionLabel = Font.system(.footnote, weight: .semibold)
        /// 正文：subheadline 15pt
        static let body = Font.system(.subheadline, weight: .regular)
        /// 正文强调：subheadline 15pt semibold
        static let bodyStrong = Font.system(.subheadline, weight: .semibold)
    }

    /// 全局动效节奏：同一套曲线，页面之间才不会「有的滑有的跳」。
    enum Motion {
        /// 列表、卡片、数值变化（标准）
        static let standard = Animation.easeInOut(duration: 0.22)
        /// 弹层、抽屉、选择器切换（略快、收尾干脆）
        static let quick = Animation.easeOut(duration: 0.16)
        /// 展开/收起、进度环推进（带一点回弹，但不晃动）
        static let reveal = Animation.spring(response: 0.42, dampingFraction: 0.86)
        /// 选中态药丸滑动
        static let selection = Animation.spring(response: 0.32, dampingFraction: 0.82)
        /// 关键数字与图表 400ms 生长（docs41 §4.5 cubic-bezier(0.2,0,0,1) 等价）
        static let numericReveal = Animation.timingCurve(0.2, 0, 0, 1, duration: 0.4)
        /// 按钮按下整块下沉 2px / 60ms（docs41 §4.1）
        static let press = Animation.easeOut(duration: 0.06)

        /// 人因 #10：系统开启「减弱动态效果」时不播放位移 / 缩放 / 回弹，直接返回 nil。
        static func resolved(_ animation: Animation?, reduceMotion: Bool) -> Animation? {
            reduceMotion ? nil : animation
        }
    }

    // 预设主题（只换强调色）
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

    /// 多系列固定 8 色（Echo 式：数据色固定、不和强调色混用）；超过 8 个再按黄金角兜底生成。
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
            // 色相旋转之外再让相邻两片亮度交替拉开（浅色 0.70/0.54，深色 0.94/0.72），
            // 适配浅/深卡片底，避免靛蓝在深底发灰、相邻两片明度撞车。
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

    /// 明暗两套颜色
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {        self.init(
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

    /// 与白色混合，用于深色模式下提亮品牌色
    func lightened(by amount: CGFloat) -> UIColor {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return self }
        let t = min(max(amount, 0), 1)
        return UIColor(
            red: r + (1 - r) * t,
            green: g + (1 - g) * t,
            blue: b + (1 - b) * t,
            alpha: a
        )
    }
    /// 与黑色混合，用于需要压暗并保持白字对比度的颜色。
    func darkened(by amount: CGFloat) -> UIColor {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return self }
        let t = min(max(amount, 0), 1)
        return UIColor(red: r * (1 - t), green: g * (1 - t), blue: b * (1 - t), alpha: a)
    }

    /// WCAG 2.1 相对亮度（sRGB），用于品牌色与文字颜色的自动对比度校正。
    func relativeLuminance() -> CGFloat {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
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

    /// 逐步向白（或黑）混合，直到与目标底色的对比度达到最低要求；原色已经达标则原样返回。
    func adjustedForContrast(against background: UIColor, minimumRatio: CGFloat, lighter: Bool) -> UIColor {
        if contrastRatio(against: background) >= minimumRatio { return self }
        var step: CGFloat = 0.04
        while step <= 1 {
            let candidate = lighter ? lightened(by: step) : darkened(by: step)
            if candidate.contrastRatio(against: background) >= minimumRatio { return candidate }
            step += 0.04
        }
        return lighter ? .white : .black
    }
}

// MARK: - 统一样式

extension View {
    /// 统一卡片：动态背景 + 极细描边（深色下靠描边区分层次，而不是阴影）
    func cardStyle(radius: CGFloat = Theme.Radius.card, padding: CGFloat? = nil) -> some View {
        modifier(CardStyleModifier(radius: radius, padding: padding))
    }

    /// 键帽 / 拇指区按钮：纸面 + 1px 细描边 + 3px 实色底唇（无模糊阴影/玻璃）。
    func keycapStyle() -> some View {
        modifier(KeycapStyleModifier())
    }

    /// 主 CTA 的 3px 实色底唇（无模糊/辉光），与键帽同一套纸板几何。
    func primaryActionLip(enabled: Bool = true) -> some View {
        modifier(PrimaryActionLipModifier(enabled: enabled))
    }

    /// 顶部工具栏胶囊：周期控件与右侧操作组共用同一容器，消除边框/高度/留白不一致。
    /// 系统工具栏按钮的胶囊底：让「报销 / 资产 / 账户」这些页的角上按钮
    /// 和明细页、统计页自绘顶部栏的胶囊观感一致（1.0.296 统一）。
    func toolbarCapsuleLabel() -> some View {
        modifier(ToolbarCapsuleLabel())
    }

    func toolbarCapsuleStyle() -> some View {
        modifier(ToolbarCapsuleStyle())
    }

    /// 二级页统一底部避让。
    /// 二级页 push 后底栏已通过 `hidesLedgerTabBarOnPush` 收起，所以这里只需留 16pt 呼吸，
    /// 不再叠加 60pt（否则列表滚到底会多出 70pt 空白尾巴）。
    /// 常驻 Tab 根页各自用 96/112pt 底部留白，不依赖这个方法。
    func ledgerTabBarClearance() -> some View {
        safeAreaPadding(.bottom, Theme.Spacing.l)
    }

    /// 二级列表页统一左右页边距为 16pt，和今天/统计/资产的卡片左右缘对齐
    ///（系统 insetGrouped 默认约 19.5pt，真机对照会明显宽出一截）。
    func ledgerListMargins() -> some View {
        contentMargins(.horizontal, Theme.Spacing.l, for: .scrollContent)
    }
}

/// 全 App 唯一的卡片容器（设计语言 v2）：浅色 = 白底 + 0.5pt 暖灰细描边 + 极轻投影；
    /// 深色 = 暖黑面 + 0.5pt 细描边（深色下阴影基本不可见，靠明度差与描边分层）。
    /// 1px 细线 + 轻投影是 Echo 式「几何精确」的质感来源，而不是更重的阴影或更大的圆角。
    private struct CardStyleModifier: ViewModifier {
    let radius: CGFloat
    let padding: CGFloat?

    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .padding(padding ?? 0)
            .background(
                Theme.cardBackground,
                in: RoundedRectangle(cornerRadius: radius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Theme.divider.opacity(scheme == .dark ? 0.9 : 1), lineWidth: 1)
            }
            // Echo 实际源码的「纸板厚度」：2px 实色底唇（y=2, blur=0, 颜色取描边色），不用模糊阴影/辉光。
            .shadow(color: Theme.divider.opacity(scheme == .dark ? 0.9 : 1), radius: 0, x: 0, y: 2)
    }
}

private struct KeycapStyleModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let lip = Theme.divider.opacity(scheme == .dark ? 0.9 : 1)
        return content
            .background(Theme.controlBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(lip, lineWidth: 1)
            }
            .shadow(color: lip, radius: 0, x: 0, y: 3)
    }
}

private struct PrimaryActionLipModifier: ViewModifier {
    let enabled: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let lip = enabled
            ? Theme.accentSolid.opacity(scheme == .dark ? 0.75 : 0.65)
            : Theme.divider
        return content.shadow(color: lip, radius: 0, x: 0, y: 3)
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
                    .strokeBorder(Theme.divider.opacity(0.8), lineWidth: 0.5)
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

/// 统一页面顶栏：左标题 + 可选副标题，右侧只放一个 44pt 圆形图标按钮（或等价入口）。
/// 今天 / 统计 / 资产 / 设置全部走这一套，消除「有的圆、有的胶囊、大小不一、双层玻璃」。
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
                        // 默认单行保持紧凑；.xxLarge 起允许两行，避免大字号把问候语截成「…就更…」。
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

/// 全 App 唯一的顶栏/角标圆形图标按钮：44×44、白底细描边、17pt semibold，图标用主文字色。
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
                .overlay(Circle().strokeBorder(Theme.divider.opacity(0.9), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(label)
    }
}

/// 主卡（今天 / 统计 / 资产 / 月报 / 年度 / 报销 / 预算 / 账户详情）共用同一外壳：
/// Cookie 式浅灰绿平面大卡、与普通卡片同一档 20pt 圆角、20pt 内边距，去掉深色渐变换和右上角装饰圆。
struct HeroCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        // Echo 式 flat 主角：与纸面同色、无框无灰底，只靠字阶/留白建立视觉焦点；次级信息才装进 cardStyle。
        content
            .padding(.vertical, Theme.Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 主卡顶部一行：左标签（二级灰）+ 右侧品牌浅底药丸（可操作/口径提示）。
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
                // accent 只留给导航/主 CTA/单系列图；Hero 副标题改为安静的中性说明，不再铺药丸。
                Text(trailing)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
        }
        .font(Theme.Fonts.footnoteStrong)
    }
}

/// 主卡大金额：38pt 粗体、等宽数字、主文字色（浅色黑 / 深色白），所有主卡完全一致。
struct HeroAmountText: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(text)
            .font(Theme.Fonts.amountXL)
            .monospacedDigit()
            .foregroundStyle(.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.52)
            .contentTransition(.numericText())
            .animation(Theme.Motion.resolved(Theme.Motion.numericReveal, reduceMotion: reduceMotion), value: text)
    }
}

/// 主卡底部指标：12pt 二级灰标题 + 16pt 主文字色数值，固定同一对比度。
struct HeroMetric: View {
    let title: String
    let value: String
    var valueColor: Color? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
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
            .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

struct PremiumEmptyState: View {
    let systemImage: String
    let title: String
    let message: String
    /// 规范：空态 = 图标 + 一句话 + 一个按钮（下一步动作），不只是「暂无数据」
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

/// 列表里的「这段没有内容」：统一字号、统一左内边距，不再各页各写一个 Text("暂无")。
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

/// 状态徽标：全 App 统一的胶囊小标签（草稿 / 已结清 / 退款 / 口径等）。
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
        // iOS 26/27 系统工具栏本身会给按钮一个原生玻璃底；这里只保证 44pt 触控热区，
        // 不再自绘第二层胶囊，避免「双层按钮」和大小不一。
        content
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

// MARK: - 二级页隐藏底部 Tab 栏

/// 按 Tab 维度记录「当前栈里压了几层二级页」。
/// 自定义底栏挂在 RootTabView 的 safeAreaInset 上，系统不会像 TabView 那样在 push 时自动收起；
/// 二级页出现时把对应 Tab 的底栏收起，返回根页后恢复，既多出 60pt 内容空间，也避免底部误触切 Tab。
/// 每个 Tab 独立计数：在「今天」里进了详情后切到「洞察」，洞察根页的底栏仍然正常显示。
final class LedgerTabBarState: ObservableObject {
    @Published private(set) var hiddenTabs: Set<LedgerTab> = []
    /// 每个二级页一个 token，而不是简单计数：同一视图重复 onAppear 不会把深度加高导致底栏永久消失。
    private var tokens: [LedgerTab: Set<UUID>] = [:]
    /// 待恢复任务用一次性 token 标识，而不是 DispatchWorkItem：
    /// 同一实例重复 enter / revealIfAtRoot / 再次 leave 只需清掉 token 就使旧回调失效，
    /// 测试也可注入同步调度器，不依赖主队列定时器与 RunLoop 时序。
    private var pendingShow: [LedgerTab: UUID] = [:]
    /// 恢复底栏前的确认窗口；默认 0.15s 覆盖嵌套 push 的 onDisappear/onAppear 先后差，
    /// 根页 onAppear 时会走 revealIfAtRoot 立即恢复；测试可缩短。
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

    /// 根页重新出现时调用：栈已空就立刻取消延迟恢复，避免返回根页后底栏晚一拍出现。
    func revealIfAtRoot(_ tab: LedgerTab) {
        pendingShow[tab] = nil
        if tokens[tab]?.isEmpty ?? true {
            hiddenTabs.remove(tab)
        }
    }

    func leave(_ tab: LedgerTab, token: UUID) {
        tokens[tab]?.remove(token)
        guard (tokens[tab]?.isEmpty ?? true) else { return }
        // 嵌套 push 转场瞬间可能先收到上一页的 onDisappear、再收到新页的 onAppear；
        // 延迟 0.15s 确认没有新页接棒再恢复底栏，避免底栏在推入动画中闪回并跳动 60pt。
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
    /// 当前 Tab 是否在前台显示：隐藏层（opacity 0）里的 @Query 仍会触发 body，
    /// 各 Tab 根页据此跳过重型派生计算，切回时再补算。
    var ledgerIsActiveTab: Bool {
        get { self[LedgerIsActiveTabKey.self] }
        set { self[LedgerIsActiveTabKey.self] = newValue }
    }
    /// 由 RootTabView 注入；截图测试 / 预览里没有注入时为 nil，修饰器自动变成空操作。
    var ledgerTabBarState: LedgerTabBarState? {
        get { self[LedgerTabBarStateKey.self] }
        set { self[LedgerTabBarStateKey.self] = newValue }
    }

    /// 当前视图树属于哪个 Tab，二级页收起底栏时用它定位计数。
    var ledgerOwnerTab: LedgerTab {
        get { self[LedgerOwnerTabKey.self] }
        set { self[LedgerOwnerTabKey.self] = newValue }
    }
}

private struct LedgerTabBarFloatsOverContentKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    /// RootTabView 注入 true：App 运行时自定义底栏挂在 safeAreaInset 上、浮在内容之上，
    /// 页面主体依旧铺到屏幕底部，右下角这种「固定悬浮」的元素（首页 FAB）必须自己再让出一个
    /// `Theme.Layout.tabBarHeight`（1.0.524 真机实测 FAB 被底栏整块盖住）。
    /// CI 截图 / 预览是把底栏排在内容下方的 VStack 合成，保持默认 false 才不会被多抬一次。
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
            .onDisappear { state?.leave(owner, token: token) }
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
    /// 贴在 push 进入的二级页根视图上：页面显示期间收起根 Tab 栏，返回后恢复。
    func hidesLedgerTabBarOnPush() -> some View {
        modifier(LedgerTabBarHider())
    }

    /// 贴在常驻 Tab 根页内容上：返回根页时若栈已空立即恢复底栏，不必等 0.15s 延迟。
    func revealsLedgerTabBarOnRoot() -> some View {
        modifier(LedgerTabBarRootRevealer())
    }
}
