import Foundation

/// 纯 Swift sRGB 颜色数学（不依赖 SwiftUI / UIKit），供柔彩色盘与日历热力色阶在 Domain 层计算和单测。
/// 混合算法与 `UIColor.lightened(by:) / darkened(by:)` 完全一致（在线性插值 sRGB 通道）。
enum SolidColorMath {
    static func channels(_ hex: UInt32) -> (Double, Double, Double) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        return (r, g, b)
    }

    static func pack(r: Double, g: Double, b: Double) -> UInt32 {
        let ri = UInt32(max(0, min(255, (r * 255).rounded())))
        let gi = UInt32(max(0, min(255, (g * 255).rounded())))
        let bi = UInt32(max(0, min(255, (b * 255).rounded())))
        return (ri << 16) | (gi << 8) | bi
    }

    /// 把 `fraction` 比例的 `other` 混入 `base`（fraction=0 返回 base，1 返回 other）。
    static func mix(base: UInt32, other: UInt32, fraction: Double) -> UInt32 {
        let t = max(0, min(1, fraction))
        let a = channels(base)
        let b = channels(other)
        return pack(r: a.0 + (b.0 - a.0) * t, g: a.1 + (b.1 - a.1) * t, b: a.2 + (b.2 - a.2) * t)
    }

    static func luminance(_ hex: UInt32) -> Double {
        let (r, g, b) = channels(hex)
        func lin(_ v: Double) -> Double {
            v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a)
        let lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func adjustContrast(hex: UInt32, against backgrounds: [UInt32], minRatio: Double, lighter: Bool) -> UInt32 {
        func passes(_ c: UInt32) -> Bool {
            backgrounds.allSatisfy { contrast(c, $0) >= minRatio }
        }
        if passes(hex) { return hex }
        var step = 0.02
        while step <= 1.0001 {
            let target: UInt32 = lighter ? 0xFFFFFF : 0x000000
            let candidate = mix(base: hex, other: target, fraction: min(1, step))
            if passes(candidate) { return candidate }
            step += 0.02
        }
        return lighter ? 0xFFFFFF : 0x000000
    }

    /// 稳定的 FNV-1a 字符串哈希（避免 Swift `hashValue` 每次启动随机化导致分类颜色跨页乱跳）。
    static func stableHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return hash
    }
}

/// 分类横条与分类识别的「清透柔彩色盘」（哈记米实测柔彩色值）。
/// 同一分类按名称稳定映射到同一颜色（跨月、跨页、跨排行名次都不变色）；「其他 / 未分类」固定中性灰。
enum CategoryBarPalette {
    /// 用户拍板的实测柔彩 6 色：玫红 / 橘橙 / 柠檬黄 / 薄荷绿 / 天蓝 / 紫罗兰。
    static let pastelHexes: [UInt32] = [
        0xEA6084, 0xF0904E, 0xF6D260, 0x54B496, 0x4284DE, 0x6C63D8
    ]

    /// 「其他 / 未分类」中性灰。
    static let neutralHex: UInt32 = 0x9AA3A8

    static func isNeutralCategory(name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed == "其他" || trimmed == "未分类" || trimmed.hasPrefix("其他 ") || trimmed == "其他收入"
    }

    static func hex(forCategoryName name: String) -> UInt32 {
        if isNeutralCategory(name: name) { return neutralHex }
        let index = Int(SolidColorMath.stableHash(name) % UInt64(pastelHexes.count))
        return pastelHexes[index]
    }
}

/// 日历热力色阶：单一主题色的 4 档纯色深浅（零渐变！），每档都自动校验其上文字对比 ≥4.5。
enum CalendarHeatScale {
    static let levelCount = 4

    /// 返回下标 0…4 共 5 个实色 hex：0 = 无开销底（卡片浅底），1…4 = 由浅到深的单色系纯色填充。
    static func fills(accentHex: UInt32, cardHex: UInt32, dark: Bool) -> [UInt32] {
        if dark {
            let lightAccent = SolidColorMath.adjustContrast(hex: accentHex, against: [cardHex], minRatio: 4.6, lighter: true)
            let fractions: [Double] = [0.0, 0.18, 0.30, 0.44, 0.62]
            return fractions.map { fraction in
                SolidColorMath.mix(base: cardHex, other: lightAccent, fraction: fraction)
            }
        } else {
            let darkAccent = SolidColorMath.adjustContrast(hex: accentHex, against: [0xFFFFFF], minRatio: 4.6, lighter: false)
            let fractions: [Double] = [0.0, 0.10, 0.20, 0.32, 0.50]
            return fractions.map { fraction in
                SolidColorMath.mix(base: cardHex, other: darkAccent, fraction: fraction)
            }
        }
    }

    /// 该色阶格子上应当使用的文字颜色 hex（优先深色墨，其次浅色白；极端中间色取两者中对比更高者兜底）。
    static func textHex(forFill fill: UInt32) -> UInt32 {
        if SolidColorMath.contrast(0x1F2421, fill) >= 4.5 { return 0x1F2421 }
        if SolidColorMath.contrast(0xFFFFFF, fill) >= 4.5 { return 0xFFFFFF }
        return SolidColorMath.contrast(0x1F2421, fill) >= SolidColorMath.contrast(0xFFFFFF, fill) ? 0x1F2421 : 0xFFFFFF
    }
}
