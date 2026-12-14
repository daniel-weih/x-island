import AppKit
import SwiftUI

private extension IslandInterfaceLanguage {
    func updateDate(_ date: Date) -> String {
        let locale = Locale(identifier: text("zh_CN", "en_US"))
        return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale))
    }
}

struct CodexConfigurationUpdateCard: View {
    @ObservedObject var service: CodexConfigurationService
    let language: IslandInterfaceLanguage
    let theme: IslandColorTheme
    @Environment(\.displayScale) private var displayScale
    @Binding var activeMenu: IslandSettingsMenu?

    var body: some View {
        GeometryReader { geometry in
            controls(width: geometry.size.width)
                .frame(height: IslandLayout.settingsRowHeight)
        }
        .onChange(of: service.isRefreshing) { refreshing in
            if refreshing && activeMenu == .refreshModel { activeMenu = nil }
        }
        .padding(.horizontal, 9)
        .frame(height: IslandLayout.settingsRowHeight)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(.white.opacity(0.028))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(.white.opacity(0.065), lineWidth: 1 / max(1, displayScale)))
                .allowsHitTesting(false)
        }
    }

    private func controls(width: CGFloat) -> some View {
        let compact = width < 410
        let spacing: CGFloat = compact ? 5 : 6
        let refreshWidth: CGFloat = compact ? 54 : 66
        let intervalWidth: CGFloat = compact ? 74 : 98
        // Right-align each menu unless its leading edge would cross the card's content inset.
        let menuWidth = IslandSelectionMenuStyle.width + 2 * IslandSelectionMenuStyle.inset
        let intervalEnd = width - refreshWidth - spacing
        let modelEnd = intervalEnd - intervalWidth - spacing

        return HStack(spacing: spacing) {
            if width >= 446 {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(theme.accent.opacity(0.78))
                    .frame(width: 30, height: 30)
                    .background(theme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
                    .allowsHitTesting(false)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(language.text("模型评分与价格", "Scores & prices"))
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1).allowsTightening(true).minimumScaleFactor(compact ? 0.78 : 0.92)
                Text(statusText(compact: compact))
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(service.error == nil ? .white.opacity(0.28) : .orange)
                    .lineLimit(1).allowsTightening(true).minimumScaleFactor(compact ? 0.75 : 0.82)
                    .help(service.error ?? quotaText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(activeMenu == nil)
            IslandPickerButton(title: modelTitle, systemImage: compact ? nil : "cpu", theme: theme,
                               width: compact ? 118 : 141,
                               isPresented: $activeMenu.presents(.refreshModel)) {
                RefreshModelPicker(service: service, language: language, theme: theme,
                                   isPresented: $activeMenu.presents(.refreshModel))
                    .offset(x: max(0, menuWidth - modelEnd))
            }
            .minimumScaleFactor(0.78)
            .disabled(service.isRefreshing)
            .accessibilityLabel(language.text("刷新模型", "Refresh model"))
            .accessibilityValue(selectionDetails)
            .accessibilityIdentifier("refresh-model-picker")
            .help(selectionDetails + "\n" + quotaText)

            IslandPickerButton(title: intervalTitle(compact: compact), systemImage: compact ? nil : "calendar", theme: theme,
                               width: intervalWidth,
                               isPresented: $activeMenu.presents(.refreshInterval)) {
                RefreshIntervalPicker(service: service, language: language, theme: theme,
                                      isPresented: $activeMenu.presents(.refreshInterval))
                    .offset(x: max(0, menuWidth - intervalEnd))
            }
            .minimumScaleFactor(0.82)
            .accessibilityLabel(language.text("自动刷新周期", "Automatic refresh interval"))
            .accessibilityValue(intervalTitle(compact: false))
            .accessibilityIdentifier("model-update-interval")
            .help(language.text("设置自动刷新周期（1–365 天）", "Set the refresh interval (1–365 days)"))
            Button {
                activeMenu = nil
                service.updateNow()
            } label: {
                Text(service.isRefreshing ? language.text("刷新中", "Refreshing") : language.text("立即刷新", "Refresh"))
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(theme.accent.opacity(service.isRefreshing ? 0.4 : 0.82))
                    .lineLimit(1).minimumScaleFactor(0.86)
                    .padding(.horizontal, compact ? 2 : 6)
                    .frame(width: refreshWidth, height: IslandSelectionMenuStyle.buttonHeight)
                    .background(theme.accent.opacity(0.075), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(service.isRefreshing)
            .help(quotaText)
            .accessibilityIdentifier("refresh-model-data")
        }
    }

    private func intervalTitle(compact: Bool) -> String {
        let days = service.intervalDays
        let short = days == 1 ? "Daily" : "\(days) days"
        return language.text("每 \(days) 天", compact ? short : "Every \(days)d")
    }

    private var modelTitle: String {
        let target = service.refreshTarget
        guard let id = target.model else {
            return language.text("跟随 \(target.provider.label)", "\(target.provider.label) default")
        }
        let name = service.configuration?.refreshModelName ?? id
        // Keep the distinguishing model and effort visible in the compact settings row.
        switch target.provider {
        case .antigravity:
            return name.replacingOccurrences(of: #"^Gemini ([0-9.]+) "#, with: "G$1 ", options: .regularExpression)
                .replacingOccurrences(of: "^Claude ", with: "", options: .regularExpression)
                .replacingOccurrences(of: #" \(([^()]+)\)$"#, with: " $1", options: .regularExpression)
        case .kimi:
            return name.replacingOccurrences(of: #" \(Retiring .+\)$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: " Highspeed 2x Usage Cost", with: " · 2×")
                .replacingOccurrences(of: " Highspeed", with: " HS")
        case .codex: return service.configuration?.catalog?.first { $0.id == id }?.displayName ?? id
        }
    }

    private var selectionDetails: String {
        let target = service.refreshTarget
        guard let id = target.model else { return modelTitle }
        let fullName = service.configuration?.refreshModelName ?? modelTitle
        return "\(target.provider.label) · \(fullName)\n\(id)"
    }

    private var quotaText: String {
        let provider = service.refreshTarget.provider.label
        return language.text("消耗 \(provider) 额度", "Uses \(provider) quota")
    }

    private func statusText(compact: Bool) -> String {
        if service.isRefreshing { return language.text("正在更新…", "Updating…") }
        switch service.aaOnlyIssue {
        case .retained:
            return language.text("AA 待刷新", "AA pending")
        case .incomplete(let models):
            if models.count == 1, let model = models.first {
                return language.text("AA 失败 · \(model)", "AA · \(model)")
            }
            return language.text("AA 失败 · \(models.count) 个模型", "AA failed (\(models.count))")
        case nil: break
        }
        if service.error != nil { return language.text("更新异常 · 查看详情", "Update failed") }
        let provider = service.refreshTarget.provider.label
        return language.text(compact ? "\(provider) 额度" : "用 \(provider) 额度", "\(provider) quota")
    }
}

private struct RefreshIntervalPicker: View {
    @ObservedObject var service: CodexConfigurationService
    let language: IslandInterfaceLanguage
    let theme: IslandColorTheme
    @Binding var isPresented: Bool
    @State private var draft: String
    @State private var saveFailed = false

    init(service: CodexConfigurationService, language: IslandInterfaceLanguage,
         theme: IslandColorTheme, isPresented: Binding<Bool>) {
        self.service = service
        self.language = language
        self.theme = theme
        _isPresented = isPresented
        _draft = State(initialValue: String(service.intervalDays))
    }

    private var days: Int? {
        guard let value = Int(draft.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...365).contains(value) else { return nil }
        return value
    }

    var body: some View {
        VStack(spacing: IslandSelectionMenuStyle.spacing) {
            HStack {
                Text(language.text("自动刷新周期", "Refresh interval"))
                Spacer()
                Text(language.text("1–365 天", "1–365 days"))
            }
            .font(.system(size: 9.5, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.48))
            .padding(.horizontal, 8)
            .frame(height: 18)

            ForEach([1, 3, 7, 14, 30], id: \.self) { value in
                let selected = days == value
                Button { draft = String(value) } label: {
                    IslandSelectionMenuLabel(
                        title: language.text("每 \(value) 天", value == 1 ? "Every day" : "Every \(value) days"),
                        isSelected: selected, theme: theme
                    )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Divider().overlay(.white.opacity(0.08))
            HStack(spacing: 6) {
                stepButton(-1)
                TextField("1–365", text: $draft)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .monospacedDigit()
                    .frame(width: 54, height: 24)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityLabel(language.text("间隔天数", "Interval in days"))
                    .accessibilityIdentifier("refresh-interval-days")
                    .onSubmit(save)
                stepButton(1)
                Text(language.text("天", days == 1 ? "day" : "days"))
                Spacer()
                Button(action: save) {
                    Text(language.text("保存", "Save")).fontWeight(.semibold)
                        .foregroundStyle(theme.accent.opacity(days == nil ? 0.4 : 0.9))
                        .padding(.horizontal, 12).frame(height: 24)
                        .modifier(IslandPickerSurface(theme: theme, isActive: days != nil))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(days == nil)
                .accessibilityIdentifier("save-refresh-interval")
            }
            .foregroundStyle(.white.opacity(0.78))
            .padding(.horizontal, 8)
            .padding(.top, 5)

            Group {
                if saveFailed {
                    Text(language.text("保存失败，请检查配置文件权限。", "Could not save. Check file permissions."))
                        .foregroundStyle(.orange)
                } else if let days {
                    if let next = service.nextUpdate(afterDays: days), next > .now {
                        Text(language.text("下次刷新  ", "Next refresh  ") + language.updateDate(next))
                    } else if service.isRefreshing {
                        Text(language.text("正在刷新…", "Refreshing…"))
                    } else {
                        Text(language.text("保存后立即刷新，消耗 \(service.refreshTarget.provider.label) 额度。",
                                           "Saving refreshes now using \(service.refreshTarget.provider.label) quota."))
                            .foregroundStyle(.orange)
                    }
                } else {
                    Text(language.text("请输入 1–365 的整数。", "Enter a whole number from 1 to 365."))
                        .foregroundStyle(.orange)
                }
            }
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.55))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 5)
        }
        .font(.system(size: 11.5, weight: .medium, design: .rounded))
        .frame(width: IslandSelectionMenuStyle.width)
        .modifier(IslandSelectionMenuStyle())
        .environment(\.colorScheme, .dark)
        .onChange(of: draft) { _ in saveFailed = false }
    }

    private func stepButton(_ change: Int) -> some View {
        let next = (days ?? service.intervalDays) + change
        return Button { draft = String(next) } label: {
            Image(systemName: change > 0 ? "plus" : "minus")
                .frame(width: 24, height: 24)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!(1...365).contains(next))
        .accessibilityLabel(change > 0 ? language.text("增加一天", "Add one day") : language.text("减少一天", "Subtract one day"))
    }

    private func save() {
        guard let days else { return }
        service.setIntervalDays(days)
        if service.intervalDays == days { isPresented = false }
        else { saveFailed = true }
    }
}

private struct CodexModelInfoCardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.07), lineWidth: 1))
    }
}

private func modelGridRows<Cells: View>(
    _ rows: [CodexModelConfiguration.ModelRow], language: IslandInterfaceLanguage, valueOpacity: Double,
    @ViewBuilder cells: @escaping (CodexModelConfiguration.CatalogModel) -> Cells
) -> some View {
    let firstPreviousID = rows.first(where: \.isPreviousVersion)?.id
    return ForEach(rows) { row in
        if row.id == firstPreviousID {
            Divider().overlay(.white.opacity(0.08)).gridCellUnsizedAxes(.horizontal)
        }
        let name = row.model.displayName
        let label = row.isPreviousVersion ? name + language.text("（上一版）", " (previous version)") : name
        GridRow {
            Text(name).lineLimit(1)
                .foregroundStyle(.white.opacity(row.isPreviousVersion ? 0.46 : 0.8))
                .help(label).accessibilityLabel(label)
            cells(row.model)
        }
        .foregroundStyle(.white.opacity(row.isPreviousVersion ? 0.46 : valueOpacity))
    }
}

struct CodexModelInformationPage: View {
    @ObservedObject var service: CodexConfigurationService
    let language: IslandInterfaceLanguage
    let theme: IslandColorTheme
    let onBack: () -> Void
    @State private var showsUpdateDetails = false

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Button(action: onBack) { Image(systemName: "chevron.left") }.buttonStyle(.plain)
                Text(language.text("模型评分与价格", "Model scores & prices")).fontWeight(.semibold).fixedSize()
                Button { showsUpdateDetails = true } label: {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(width: 18, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(language.text("查看更新详情", "View update details"))
                .accessibilityLabel(language.text("更新详情", "Update details"))
                .accessibilityIdentifier("model-update-details")
                .background(IslandPopoverAnchor(isPresented: $showsUpdateDetails) {
                    updateDetails
                })
                Spacer()
            }
            .font(.system(size: 12))
            .padding(.horizontal, IslandLayout.contentHorizontalInset)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if service.isRefreshing {
                        Text(language.text("正在获取最新配置…", "Fetching latest configuration…")).foregroundStyle(theme.accent)
                    }
                    if service.catalogUnavailable {
                        Text(language.text("Codex 目录暂不可用，按已有模型刷新。", "Codex catalog unavailable. Using known models."))
                            .foregroundStyle(.secondary)
                    }
                    if let error = service.error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
                    CodexAAScoresSection(configuration: service.configuration, language: language)
                    VStack(alignment: .leading, spacing: 4) {
                        ViewThatFits(in: .horizontal) {
                            pricingTable
                            ScrollView(.horizontal) {
                                pricingTable.fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        if service.configuration?.catalog?.isEmpty != false {
                            Text(language.text("连接 Codex 后显示其模型目录", "Connect Codex to include its models")).foregroundStyle(.white.opacity(0.4))
                        }
                    }
                    .modifier(CodexModelInfoCardStyle())
                }
                .font(.system(size: 11))
                .padding(.horizontal, IslandLayout.contentHorizontalInset)
                .padding(.bottom, IslandLayout.expandedBottomPadding)
            }
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: IslandLayout.expandedBottomPadding)
                }
            }
        }
        .foregroundStyle(.white.opacity(0.8))
        .padding(.top, 6)
    }

    private var pricingTable: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
            GridRow(alignment: .firstTextBaseline) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(language.text("API 价格", "API pricing")).fontWeight(.semibold)
                    Text(language.text("（$ / 百万 Token）", "($ / 1M tokens)"))
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.45))
                }
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(language.text("标准文本费率。OpenAI 使用短上下文价格，Gemini 使用付费档价格。",
                                    "Standard text rates. OpenAI uses short-context pricing and Gemini uses the paid tier."))
                priceHeading(language.text("输入", "Input"))
                priceHeading(language.text("缓存命中", "Cache hit"))
                priceHeading(language.text("输出", "Output"))
            }
            Divider().overlay(.white.opacity(0.08)).gridCellUnsizedAxes(.horizontal)
            modelGridRows(service.configuration?.pricingModels ?? [], language: language, valueOpacity: 0.65) { model in
                let rate = service.configuration?.rate(for: model.id)
                priceCell(rate?.input)
                priceCell(rate?.cachedInput)
                priceCell(rate?.output)
            }
        }
    }

    private func priceHeading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
            .fixedSize()
            .frame(minWidth: 52, maxWidth: .infinity, alignment: .trailing)
            .gridColumnAlignment(.trailing)
    }

    private var updateDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(language.text("更新详情", "Update details")).fontWeight(.semibold)
            Text(language.text("用所选模型读取 OpenAI 和 Google 标准价格及 AA 评分。手动和定时刷新都会消耗 \(service.refreshTarget.provider.label) 额度。",
                               "Manual and scheduled updates use \(service.refreshTarget.provider.label) quota to extract standard OpenAI and Google prices and AA scores."))
                .foregroundStyle(.white.opacity(0.45)).fixedSize(horizontal: false, vertical: true)
            metadata(language.text("模型来源", "Provider"), service.refreshTarget.provider.label)
            metadata(language.text("刷新模型", "Refresh model"), service.refreshTarget.model ?? language.text("跟随默认", "Use default"))
            metadata(language.text("费率更新", "Pricing updated"), date(service.configuration?.pricingUpdatedAt))
            metadata(language.text("目录更新", "Catalog updated"), date(service.configuration?.catalogUpdatedAt))
            metadata(language.text("AA 更新", "AA updated"), date(service.configuration?.aaUpdatedAt))
            metadata(language.text("下次更新", "Next update"), date(service.nextUpdate))
            HStack {
                Link("OpenAI", destination: CodexConfigurationRefresh.openAIPricingURL)
                Link("Google", destination: CodexConfigurationRefresh.geminiPricingURL)
                Link("AA", destination: CodexArtificialAnalysis.modelsURL)
                Spacer()
                Button(language.text("显示配置文件", "Show configuration file")) {
                    NSWorkspace.shared.activateFileViewerSelecting([service.fileURL])
                }.buttonStyle(.plain)
            }.foregroundStyle(theme.accent)
        }
        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
        .padding(12).frame(width: 340)
        .background(Color(nsColor: NSColor(calibratedWhite: 0.065, alpha: 1)))
    }
    private func metadata(_ title: String, _ value: String) -> some View {
        HStack { Text(title).foregroundStyle(.white.opacity(0.5)); Spacer(); Text(value).monospacedDigit() }
    }
    private func priceCell(_ value: Double?) -> some View {
        let format = FloatingPointFormatStyle<Double>.Currency(code: "USD", locale: Locale(identifier: "en_US"))
            .precision(.fractionLength(2...6))
        return Text(value.map { $0.formatted(format) } ?? "—").monospacedDigit()
            .font(.system(size: 10))
            .fixedSize(horizontal: true, vertical: false)
    }
    private func date(_ date: Date?) -> String {
        date.map(language.updateDate) ?? language.text("等待首次更新", "Awaiting first update")
    }
}

struct CodexAAScoresSection: View {
    let configuration: CodexModelConfiguration?
    let language: IslandInterfaceLanguage

    var body: some View {
        let rows = configuration?.aaModels ?? []
        let efforts = configuration?.visibleAAEfforts(for: rows) ?? []
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(language.text("AA 评分", "AA scores")).fontWeight(.semibold).fixedSize()
                Text(language.text("（\(aaIndexLabel)）", "(\(aaIndexLabel))"))
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
                    .lineLimit(1).layoutPriority(1)
                if let updated = configuration?.aaUpdatedAt {
                    let updateLabel = language.text("更新于 ", "Updated ") + language.updateDate(updated)
                    Text(updateLabel)
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
                        .lineLimit(1).help(updateLabel)
                }
            }
            if !rows.isEmpty {
                ViewThatFits(in: .horizontal) {
                    scoreTable(rows, efforts: efforts)
                    ScrollView(.horizontal) {
                        scoreTable(rows, efforts: efforts).fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            if configuration?.catalog?.isEmpty != false {
                Text(language.text("连接 Codex 后显示其模型目录", "Connect Codex to include its models")).foregroundStyle(.white.opacity(0.4))
            }
        }
        .modifier(CodexModelInfoCardStyle())
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.8))
    }

    private func scoreTable(_ rows: [CodexModelConfiguration.ModelRow], efforts: [String]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
            GridRow {
                Text(language.text("模型", "Model"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(efforts, id: \.self) { effort in
                    Text(effort).frame(minWidth: 30, alignment: .trailing)
                        .gridColumnAlignment(.trailing)
                }
            }
            .font(.system(size: 10)).foregroundStyle(.white.opacity(0.4))
            Divider().overlay(.white.opacity(0.08)).gridCellUnsizedAxes(.horizontal)
            modelGridRows(rows, language: language, valueOpacity: 0.6) { model in
                ForEach(efforts, id: \.self) { effort in
                    let value = score(model.id, effort: effort)
                    Text(value ?? "—").monospacedDigit()
                        .font(.system(size: 10))
                        .accessibilityLabel(value ?? language.text("暂无评分", "No score"))
                }
            }
        }
    }

    private var aaIndexLabel: String {
        "Intelligence Index" + (configuration?.aaIndexVersion.map { " " + $0 } ?? "")
    }

    private func score(_ modelID: String, effort: String) -> String? {
        let value = configuration?.aaScores?.first { $0.model == modelID && $0.effort == effort }?.score
        return value.map { String(format: "%.1f", $0) }
    }
}
