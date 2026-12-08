import SwiftUI

struct IslandQuotaPicker: View {
    @ObservedObject var navigation: IslandNavigation
    @Binding var isPresented: Bool
    let language: IslandInterfaceLanguage
    let theme: IslandColorTheme
    @State private var isHovered = false

    private let controlWidth: CGFloat = 50
    private let menuWidth: CGFloat = 266

    var body: some View {
        let count = navigation.enabledProviders.count
        let title = language.text("订阅额度显示", "Subscription quotas")
        let summary = language.text("已启用 \(count) 个", "\(count) enabled")
        Button {
            withAnimation(.easeOut(duration: 0.12)) { isPresented.toggle() }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "gauge.with.dots.needle.50percent")
                    .font(.system(size: IslandTypography.body, weight: .semibold))
                    .foregroundStyle(theme.accent.opacity(0.78))
                    .frame(width: 30, height: 30)
                    .background(theme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))

                Text(title)
                    .font(.system(size: IslandTypography.body, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                Spacer(minLength: 8)
                IslandPickerLabel(
                    title: summary, systemImage: "checkmark.circle", theme: theme,
                    isPresented: isPresented, isHovered: isHovered
                )
                .frame(width: 116)
            }
            .padding(.horizontal, 9)
            .frame(height: IslandLayout.settingsRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(summary)
        .accessibilityIdentifier("subscription-quota-picker")
        .overlay(alignment: .bottomTrailing) {
            if isPresented {
                menu
                    .offset(x: -9, y: -34)
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
            }
        }
    }

    private var menu: some View {
        VStack(spacing: IslandSelectionMenuStyle.spacing) {
            HStack(spacing: 0) {
                Text(language.text("启用 CLI", "Enable CLI"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
                Text(language.text("展开", "Expanded")).frame(width: controlWidth)
                Text(language.text("收起", "Compact")).frame(width: controlWidth)
            }
            .font(.system(size: 9.5, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.48))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(height: 18)

            ScrollView {
                VStack(spacing: IslandSelectionMenuStyle.spacing) {
                    ForEach(IslandQuotaProvider.allCases, id: \.self) { provider in
                        option(provider)
                    }
                }
            }
            .frame(height: listHeight)
        }
        .frame(width: menuWidth)
        .modifier(IslandSelectionMenuStyle())
    }

    private var listHeight: CGFloat {
        let count = CGFloat(min(4, IslandQuotaProvider.allCases.count))
        return count * IslandSelectionMenuStyle.rowHeight + max(0, count - 1) * IslandSelectionMenuStyle.spacing
    }

    private func option(_ provider: IslandQuotaProvider) -> some View {
        let installed = navigation.installedQuotaProviders.contains(provider)
        let enabled = navigation.isProviderEnabled(provider)
        let canToggle = navigation.canToggleProvider(provider)
        let compact = navigation.compactQuotaProviders.contains(provider)
        let atLimit = navigation.compactQuotaProviders.count >= IslandNavigation.compactQuotaLimit
        let title = installed ? provider.label : language.text("\(provider.label)（未安装）", "\(provider.label) (missing)")
        let tint = enabled ? theme.accent : .gray
        let limitHelp = language.text("最多启用 \(IslandNavigation.enabledProviderLimit) 个 CLI",
                                      "Enable up to \(IslandNavigation.enabledProviderLimit) CLIs")
        return HStack(spacing: 0) {
            Button {
                navigation.setProviderEnabled(!enabled, for: provider)
            } label: {
                IslandSelectionMenuLabel(
                    title: title, isSelected: enabled, theme: theme, isAvailable: canToggle
                )
            }
            .buttonStyle(.plain)
            .disabled(!canToggle)
            .help(installed && !canToggle ? limitHelp : "")
            .accessibilityLabel(language.text("启用 \(title)", "Enable \(title)"))
            .accessibilityAddTraits(enabled ? .isSelected : [])

            quotaToggle(
                language.text("展开时显示 \(provider.label)", "Show \(provider.label) when expanded"),
                id: "expanded-quota-\(provider.rawValue)", tint: tint, selection: Binding(
                    get: { enabled && navigation.prefersExpandedQuota(provider) },
                    set: { navigation.setQuotaVisibility($0, for: provider) }
                )
            )
            .disabled(!enabled)

            quotaToggle(
                language.text("收起时显示 \(provider.label)", "Show \(provider.label) when compact"),
                id: "compact-quota-\(provider.rawValue)", tint: tint, selection: Binding(
                    get: { navigation.compactQuotaProviders.contains(provider) },
                    set: { navigation.setCompactQuotaVisibility($0, for: provider) }
                )
            )
            .disabled(!enabled || (!compact && atLimit))
            .help(language.text("收起态最多显示 \(IslandNavigation.compactQuotaLimit) 项", "Show up to \(IslandNavigation.compactQuotaLimit) compact quotas"))
        }
    }

    private func quotaToggle(_ label: String, id: String, tint: Color, selection: Binding<Bool>) -> some View {
        Toggle(label, isOn: selection)
            .labelsHidden()
            .toggleStyle(IslandToggleStyle(tint: tint))
            .frame(width: controlWidth, height: IslandSelectionMenuStyle.rowHeight)
            .accessibilityLabel(label)
            .accessibilityIdentifier(id)
    }
}
