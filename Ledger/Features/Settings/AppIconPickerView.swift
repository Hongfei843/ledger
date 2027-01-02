import SwiftUI
import UIKit

/// 可切换 App 图标选项：`alternateName == nil` 表示系统默认主图标 `AppIcon`。
enum AppIconChoice: String, CaseIterable, Identifiable {
    case classic = "AppIcon"
    case minimal = "AppIconMinimal"
    case coin = "AppIconCoin"
    case chart = "AppIconChart"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: return "经典"
        case .minimal: return "印章"
        case .coin: return "松果"
        case .chart: return "刻度"
        }
    }

    var alternateName: String? {
        self == .classic ? nil : rawValue
    }

    static func resolved(alternateIconName: String?) -> AppIconChoice {
        guard let name = alternateIconName, let match = allCases.first(where: { $0.alternateName == name }) else {
            return .classic
        }
        return match
    }
}

/// 设置页「App 图标」切换卡：四枚真实图标横排，点击调用系统 `setAlternateIconName`。
struct AppIconPickerSection: View {
    @State private var selected: AppIconChoice = .classic

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("App 图标")
                .font(Theme.Fonts.sectionLabel)
                .foregroundStyle(Theme.textSecondary)

            HStack(spacing: Theme.Spacing.s) {
                ForEach(AppIconChoice.allCases) { choice in
                    let isSelected = selected == choice
                    Button {
                        apply(choice)
                    } label: {
                        VStack(spacing: Theme.Spacing.xs) {
                            iconImage(for: choice)
                                .frame(width: 52, height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                                        .strokeBorder(isSelected ? Theme.accent : Theme.hairline, lineWidth: isSelected ? 2 : 0.5)
                                }
                            Text(choice.title)
                                .font(Theme.Fonts.small)
                                .fontWeight(isSelected ? .semibold : .regular)
                                .foregroundStyle(isSelected ? Theme.accent : Theme.textSecondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Theme.Spacing.xs)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("App 图标：\(choice.title)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("settings.appIcon.\(choice.rawValue)")
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.s)
            .frame(maxWidth: .infinity)
            .cardStyle()

            Text("切换时系统会弹一次确认")
                .font(Theme.Fonts.micro)
                .foregroundStyle(Theme.textTertiary)
        }
        .onAppear {
            selected = AppIconChoice.resolved(alternateIconName: UIApplication.shared.alternateIconName)
        }
    }

    private func apply(_ choice: AppIconChoice) {
        guard selected != choice else { return }
        let app = UIApplication.shared
        guard app.supportsAlternateIcons else { return }
        Haptics.selection()
        app.setAlternateIconName(choice.alternateName) { _ in
            Task { @MainActor in
                selected = AppIconChoice.resolved(alternateIconName: UIApplication.shared.alternateIconName)
            }
        }
    }

    @ViewBuilder
    private func iconImage(for choice: AppIconChoice) -> some View {
        if let uiImage = Self.bundledIconImage(prefix: choice.rawValue) {
            Image(uiImage: uiImage)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
        } else {
            ZStack {
                Color(hexString: choice == .chart ? "#1F352D" : "#F5F0E6")
                Image(systemName: "banknote")
                    .foregroundStyle(choice == .chart ? Color(hexString: "#E5C68D") : Theme.accent)
            }
        }
    }

    /// `build-ipa.sh` 会把每套图标的 60x60@3x（180×180）同时以 `<prefix>@3x.png` 和 `<prefix>60x60@3x.png` 拷入 App 根目录。
    static func bundledIconImage(prefix: String) -> UIImage? {
        for base in ["\(prefix)@3x", "\(prefix)60x60@3x", "\(prefix)@2x"] {
            if let path = Bundle.main.path(forResource: base, ofType: "png"),
               let image = UIImage(contentsOfFile: path) {
                return image
            }
        }
        return nil
    }
}
