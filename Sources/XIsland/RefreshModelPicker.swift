import SwiftUI

struct RefreshModelPicker: View {
    @ObservedObject var service: CodexConfigurationService
    let language: IslandInterfaceLanguage
    let theme: IslandColorTheme
    @Binding var isPresented: Bool
    @State private var provider: IslandQuotaProvider

    init(service: CodexConfigurationService, language: IslandInterfaceLanguage,
         theme: IslandColorTheme, isPresented: Binding<Bool>) {
        self.service = service
        self.language = language
        self.theme = theme
        _isPresented = isPresented
        _provider = State(initialValue: service.refreshTarget.provider)
    }

    var body: some View {
        VStack(spacing: IslandSelectionMenuStyle.spacing) {
            HStack(spacing: 1) {
                ForEach(IslandQuotaProvider.allCases, id: \.self) { choice in
                    let selected = choice == provider
                    Button { provider = choice } label: {
                        Text(choice.label)
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(selected ? theme.accent.opacity(0.9) : .white.opacity(0.55))
                            .frame(maxWidth: .infinity, minHeight: IslandSelectionMenuStyle.rowHeight)
                            .background(selected ? theme.accent.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(language.text("模型来源", "Provider"))
            .accessibilityIdentifier("refresh-provider")
            RefreshModelList(provider: provider, service: service, language: language, theme: theme,
                             isPresented: $isPresented)
                .id(provider)
                .disabled(service.isRefreshing)
        }
        .frame(width: IslandSelectionMenuStyle.width)
        .modifier(IslandSelectionMenuStyle())
        .environment(\.colorScheme, .dark)
    }
}

private struct RefreshModelList: View {
    let provider: IslandQuotaProvider
    @ObservedObject var service: CodexConfigurationService
    let language: IslandInterfaceLanguage
    let theme: IslandColorTheme
    @Binding var isPresented: Bool
    @State private var choices: [RefreshModelOption] = []
    @State private var failed = false
    @State private var saveFailed = false
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: IslandSelectionMenuStyle.spacing) {
            option(nil, title: language.text("跟随 \(provider.label) 默认模型", "Use \(provider.label) default"))
            Divider().overlay(.white.opacity(0.08))
            // Keep the provider tabs still while the CLI loads or the list changes.
            VStack(spacing: IslandSelectionMenuStyle.spacing) {
                if failed {
                    HStack {
                        Text(language.text(choices.isEmpty ? "请检查 CLI 和登录状态" : "暂时显示缓存的模型",
                                           choices.isEmpty ? "Check CLI and sign-in" : "Showing cached models"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(language.text("重试", "Retry")) { attempt += 1 }
                            .buttonStyle(.plain)
                            .foregroundStyle(theme.accent)
                    }
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .padding(.horizontal, 8)
                    .frame(height: IslandSelectionMenuStyle.rowHeight)
                }
                if !choices.isEmpty {
                    modelRows
                } else if !failed {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: IslandSelectionMenuStyle.listHeight(rows: 6))
            Divider().overlay(.white.opacity(0.08))
            Text(saveFailed
                 ? language.text("模型未保存，请检查配置文件权限。", "Model not saved. Check file permissions.")
                 : language.text("手动和定时刷新都会消耗 \(provider.label) 额度。",
                                 "Manual & auto refreshes use \(provider.label) quota."))
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(saveFailed ? .orange : .white.opacity(0.55))
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 4)
        }
        .task(id: attempt) {
            failed = false
            if provider == .codex {
                choices = (service.configuration?.catalog ?? []).map(RefreshModelOption.codex)
            }
            do {
                let options = try await RefreshCLI.models(for: provider)
                if !Task.isCancelled { choices = options }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private var modelRows: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: IslandSelectionMenuStyle.spacing) {
                    ForEach(choices) { item in option(item.id, title: item.displayName).id(item.id) }
                }.padding(.trailing, 4)
            }
            .task(id: choices) {
                guard service.refreshTarget.provider == provider, let id = service.refreshTarget.model,
                      choices.contains(where: { $0.id == id }) else { return }
                await Task.yield()
                if !Task.isCancelled { scroll.scrollTo(id, anchor: .top) }
            }
        }
    }

    private func option(_ id: String?, title: String) -> some View {
        let selected = service.refreshTarget == RefreshTarget(provider: provider, model: id)
        return Button {
            service.setRefreshModel(id, for: provider, options: choices)
            if service.refreshTarget == RefreshTarget(provider: provider, model: id) {
                withAnimation(.easeOut(duration: 0.10)) { isPresented = false }
            } else {
                saveFailed = true
            }
        } label: {
            IslandSelectionMenuLabel(title: title, isSelected: selected, theme: theme)
        }
        .buttonStyle(.plain)
        .help(id.map { $0 == title ? title : "\(title)\n\($0)" } ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
