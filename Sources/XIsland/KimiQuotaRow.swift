import SwiftUI

@MainActor
final class KimiQuotaMonitor: ObservableObject {
    @Published private(set) var state = KimiQuotaState()
    private var lastAttempt: Date?
    private var pendingRefresh: Task<Void, Never>?
    private var refreshGeneration: UInt64 = 0

    func poll(environment: @escaping () -> [String: String] = { ProcessInfo.processInfo.environment }) async {
        while !Task.isCancelled {
            await refresh(environment: environment())
            try? await Task.sleep(for: .seconds(300))
        }
    }

    func cancelPendingRefresh() {
        refreshGeneration &+= 1
        pendingRefresh?.cancel()
        pendingRefresh = nil
        state.isRefreshing = false
    }

    func refresh(environment: [String: String] = ProcessInfo.processInfo.environment) async {
        while let pendingRefresh { await pendingRefresh.value }
        guard !Task.isCancelled else { return }
        if let lastAttempt, Date().timeIntervalSince(lastAttempt) < 60 { return }
        state.isRefreshing = true
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let request = Task {
            defer {
                if self.refreshGeneration == generation {
                    self.pendingRefresh = nil
                }
            }
            do {
                let snapshot = try await KimiQuotaReader.readSnapshot(environment: environment)
                guard self.refreshGeneration == generation else { return }
                lastAttempt = Date()
                state = KimiQuotaState(windows: snapshot.windows, plan: snapshot.plan)
            } catch is CancellationError {
                if self.refreshGeneration == generation {
                    state.isRefreshing = false
                }
            } catch {
                guard self.refreshGeneration == generation else { return }
                lastAttempt = Date()
                let quotaError = error as? KimiQuotaError ?? .unavailable
                state = KimiQuotaState(
                    windows: quotaError == .unavailable ? state.windows : [],
                    plan: quotaError == .unavailable ? state.plan : nil,
                    error: quotaError
                )
            }
        }
        pendingRefresh = request
        await request.value
    }
}

struct KimiQuotaRow: View {
    let state: KimiQuotaState
    let language: IslandInterfaceLanguage

    var body: some View {
        AccountSummaryRow(name: IslandQuotaProvider.kimi.label, badge: state.plan) {
            Text("K")
                .font(.system(size: 24, weight: .heavy, design: .rounded))
                .foregroundStyle(Color(red: 0.62, green: 0.79, blue: 1))
                .frame(width: IslandLayout.accountAvatarSize, height: IslandLayout.accountAvatarSize)
                .background(Color(red: 0.08, green: 0.15, blue: 0.27), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.10), lineWidth: 1))
                .accessibilityHidden(true)
        } quota: {
            quota
                .padding(.leading, IslandLayout.metricCenterGutter)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("kimi-account")
    }

    @ViewBuilder
    private var quota: some View {
        let windows = state.displayWindows
        if windows.count > 2 {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], spacing: 2) {
                ForEach(windows) { quotaWindow($0, compact: true) }
            }
        } else if !windows.isEmpty {
            HStack(alignment: .top, spacing: 14) {
                ForEach(windows) { quotaWindow($0, compact: false) }
            }
        } else {
            Text(status)
                .font(.system(size: IslandTypography.body, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.52))
                .lineLimit(2)
        }
    }

    private var status: String {
        if state.isRefreshing { return language.text("正在读取额度…", "Reading quota…") }
        switch state.error {
        case .executableNotFound: return language.text("未找到 Kimi Code CLI", "Kimi Code CLI was not found")
        case .unavailable: return language.text("额度暂不可用，请检查 Kimi Code 登录状态", "Quota unavailable. Check your Kimi Code sign-in.")
        case nil: return language.text("暂无 Kimi Code 额度", "No Kimi Code quota available")
        }
    }

    @ViewBuilder
    private func quotaWindow(_ window: KimiQuotaWindow, compact: Bool) -> some View {
        let time = window.resetsAt.map { quotaResetDateText($0, language: language) }
        let detail = state.error != nil
            ? language.text("上次额度", "Last known quota")
            : (time.map { language.text("\($0) 重置", "Resets \($0)") }
               ?? language.text("重置时间未知", "Reset time unavailable"))
        let view = AccountQuotaWindow(
            title: window.id.title(language: language), fraction: window.remainingFraction,
            detail: compact && state.error == nil ? time ?? detail : detail, compact: compact
        )
        if window.id == .monthTotal, let breakdown = state.monthlyBreakdown {
            view.anchorPreference(key: KimiMonthlyAnchor.self, value: .bounds) { $0 }
                .accessibilityElement(children: .combine)
                .accessibilityHint(breakdown.accessibilityText(language))
        } else {
            view.help(detail)
        }
    }
}

extension KimiQuotaWindow.ID {
    func title(language: IslandInterfaceLanguage) -> String {
        switch self {
        case .limit5h: return language.text("5 小时", "5 hours")
        case .limit7d: return language.text("每周", "Weekly")
        case .monthTotal: return language.text("月度共享", "Monthly")
        }
    }
}

struct KimiMonthlyAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private extension KimiMonthlyBreakdown {
    func percent(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0...1)))
    }

    func accessibilityText(_ language: IslandInterfaceLanguage) -> String {
        language.text(
            "本月已用 \(percent(totalUsed))，Kimi Code 占月额度 \(percent(codeUsed))，其他功能占 \(percent(otherUsed))",
            "Monthly usage \(percent(totalUsed)). Kimi Code used \(percent(codeUsed)) of the monthly quota, other features \(percent(otherUsed))."
        )
    }
}

struct KimiMonthlyPopover: View {
    let breakdown: KimiMonthlyBreakdown
    let language: IslandInterfaceLanguage
    let accent: Color
    @Environment(\.displayScale) private var displayScale
    var width: CGFloat { language == .chinese ? 177 : 210 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            item(language.text("本月已用", "Used this month"), breakdown.totalUsed, title: true)
            Rectangle().fill(.white.opacity(0.14)).frame(height: 1 / max(1, displayScale))
            item("Kimi Code", breakdown.codeUsed)
            item(language.text("其他功能", "Other features"), breakdown.otherUsed)
            Text(language.text("百分比按月度总额度计算", "Percentages of the monthly quota"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.52))
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(width: width)
        .background(Color(red: 0.049, green: 0.052, blue: 0.060), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.18), lineWidth: 1 / max(1, displayScale)))
        .shadow(color: .black.opacity(0.48), radius: 8, y: 3)
        .accessibilityHidden(true)
    }

    private func item(_ name: String, _ fraction: Double, title: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(name)
                .foregroundStyle(.white.opacity(title ? 0.94 : 0.66))
            Spacer(minLength: 4)
            Text(breakdown.percent(fraction))
                .monospacedDigit()
                .fontWeight(.semibold)
                .foregroundStyle(title ? accent : .white.opacity(0.85))
        }
        .font(.system(size: 12, weight: title ? .semibold : .medium, design: .rounded))
    }
}
