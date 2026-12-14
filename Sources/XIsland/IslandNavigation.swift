import Combine
import Foundation

enum IslandPage: String, Equatable {
    case dashboard, islandSettings, modelInformation

    var isModelInformationPage: Bool { self == .modelInformation }
}

enum IslandSettingsMenu {
    case quotas, display, refreshModel, refreshInterval

    var isRefreshMenu: Bool { self == .refreshInterval || self == .refreshModel }
}

struct IslandCLISelection<Provider: Hashable> {
    private(set) var preferred: [Provider]
    let limit: Int

    init(preferred: [Provider], limit: Int) {
        self.limit = limit
        var seen = Set<Provider>()
        self.preferred = Array(preferred.filter { seen.insert($0).inserted }.prefix(limit))
    }

    func canToggle(_ provider: Provider, installed: Set<Provider>) -> Bool {
        installed.contains(provider) && (preferred.contains(provider) || preferred.filter(installed.contains).count < limit)
    }

    @discardableResult
    mutating func setEnabled(_ enabled: Bool, for provider: Provider, installed: Set<Provider>) -> Bool {
        guard canToggle(provider, installed: installed), enabled != preferred.contains(provider) else { return false }
        if enabled {
            if preferred.count == limit, let missing = preferred.firstIndex(where: { !installed.contains($0) }) {
                preferred.remove(at: missing)
            }
            preferred.append(provider)
        } else {
            preferred.removeAll { $0 == provider }
        }
        return true
    }
}

@MainActor
final class IslandNavigation: ObservableObject {
    nonisolated static let enabledProviderLimit = 3
    nonisolated static let compactQuotaLimit = 3
    private static let activityChartKey = "xIsland.activityChartExpanded"
    private static let agyActivityChartKey = "xIsland.agyActivityChartExpanded"
    private static let hiddenQuotaProvidersKey = "xIsland.hiddenQuotaProviders"
    private static let compactQuotaProvidersKey = "xIsland.compactQuotaProviders"
    private static let enabledCLIProvidersKey = "xIsland.enabledCLIProviders"

    @Published private(set) var page: IslandPage {
        didSet { if page != .islandSettings, settingsMenu != nil { settingsMenu = nil } }
    }
    @Published var settingsMenu: IslandSettingsMenu?
    @Published private(set) var isActivityChartExpanded: Bool
    @Published private(set) var hiddenQuotaProviders: Set<IslandQuotaProvider>
    @Published private(set) var compactQuotaSelection: Set<IslandQuotaProvider>?
    @Published private(set) var cliSelection: IslandCLISelection<IslandQuotaProvider>
    @Published private(set) var installedQuotaProviders: Set<IslandQuotaProvider>
    var enabledProviders: [IslandQuotaProvider] {
        IslandQuotaProvider.allCases.filter { isProviderEnabled($0) }
    }
    var quotaProviders: [IslandQuotaProvider] {
        enabledProviders.filter { prefersExpandedQuota($0) }
    }
    var compactQuotaProviders: [IslandQuotaProvider] {
        let available = enabledProviders
        let selected = compactQuotaSelection.map { selection in
            available.filter { selection.contains($0) }
        } ?? available
        return Array(selected.prefix(Self.compactQuotaLimit))
    }
    private var returnPage: IslandPage = .dashboard
    private let defaults: UserDefaults?

    init(
        page: IslandPage = .dashboard,
        activityChartExpanded: Bool? = nil,
        hiddenQuotaProviders: Set<IslandQuotaProvider>? = nil,
        compactQuotaSelection: Set<IslandQuotaProvider>? = nil,
        installedQuotaProviders: Set<IslandQuotaProvider> = Set(IslandQuotaProvider.allCases),
        defaults: UserDefaults? = .standard,
        persistPreferences: Bool = true
    ) {
        self.page = page
        self.defaults = persistPreferences ? defaults : nil
        let hidden = defaults?.stringArray(forKey: Self.hiddenQuotaProvidersKey) ?? []
        let hiddenProviders = hiddenQuotaProviders ?? Set(hidden.compactMap(IslandQuotaProvider.init(rawValue:)))
        self.hiddenQuotaProviders = hiddenProviders
        let savedCompact = defaults?.stringArray(forKey: Self.compactQuotaProvidersKey).map {
            Set($0.compactMap(IslandQuotaProvider.init(rawValue:)))
        }
        let savedEnabled = defaults?.stringArray(forKey: Self.enabledCLIProvidersKey)
        let preferred = savedEnabled?.compactMap(IslandQuotaProvider.init(rawValue:))
            ?? IslandQuotaProvider.allCases
        self.cliSelection = IslandCLISelection(preferred: preferred, limit: Self.enabledProviderLimit)
        self.installedQuotaProviders = installedQuotaProviders
        self.compactQuotaSelection = compactQuotaSelection ?? savedCompact
        if let activityChartExpanded {
            isActivityChartExpanded = activityChartExpanded
        } else {
            let codexChartWasOpen = defaults?.bool(forKey: Self.activityChartKey) == true
            let agyChartWasOpen = defaults?.bool(forKey: Self.agyActivityChartKey) == true
            isActivityChartExpanded = codexChartWasOpen || agyChartWasOpen
            if self.defaults?.object(forKey: Self.agyActivityChartKey) != nil {
                self.defaults?.set(isActivityChartExpanded, forKey: Self.activityChartKey)
                self.defaults?.removeObject(forKey: Self.agyActivityChartKey)
            }
        }
        if savedEnabled == nil {
            saveCLISelection()
        }
    }

    func prefersExpandedQuota(_ provider: IslandQuotaProvider) -> Bool {
        !hiddenQuotaProviders.contains(provider)
    }

    func showsQuota(_ provider: IslandQuotaProvider) -> Bool {
        quotaProviders.contains(provider)
    }

    func needsQuota(_ provider: IslandQuotaProvider) -> Bool {
        showsQuota(provider) || compactQuotaProviders.contains(provider)
    }

    func prefersProviderEnabled(_ provider: IslandQuotaProvider) -> Bool {
        cliSelection.preferred.contains(provider)
    }

    func isProviderEnabled(_ provider: IslandQuotaProvider) -> Bool {
        installedQuotaProviders.contains(provider) && prefersProviderEnabled(provider)
    }

    func canToggleProvider(_ provider: IslandQuotaProvider) -> Bool {
        cliSelection.canToggle(provider, installed: installedQuotaProviders)
    }

    func setProviderEnabled(_ enabled: Bool, for provider: IslandQuotaProvider) {
        var updated = cliSelection
        guard updated.setEnabled(enabled, for: provider, installed: installedQuotaProviders) else { return }
        cliSelection = updated
        saveCLISelection()
    }

    private func saveCLISelection() {
        defaults?.set(cliSelection.preferred.map(\.rawValue), forKey: Self.enabledCLIProvidersKey)
    }

    func updateInstalledQuotaProviders(_ providers: Set<IslandQuotaProvider>) {
        guard installedQuotaProviders != providers else { return }
        installedQuotaProviders = providers
    }

    func setQuotaVisibility(_ visible: Bool, for provider: IslandQuotaProvider) {
        guard isProviderEnabled(provider), visible != prefersExpandedQuota(provider) else { return }
        if visible { hiddenQuotaProviders.remove(provider) }
        else { hiddenQuotaProviders.insert(provider) }
        defaults?.set(hiddenQuotaProviders.map(\.rawValue).sorted(), forKey: Self.hiddenQuotaProvidersKey)
    }

    func setCompactQuotaVisibility(_ visible: Bool, for provider: IslandQuotaProvider) {
        let current = compactQuotaProviders
        guard isProviderEnabled(provider), visible != current.contains(provider) else { return }
        guard !visible || current.count < Self.compactQuotaLimit else { return }
        var selection = compactQuotaSelection ?? Set(current)
        if visible {
            selection.insert(provider)
            if selection.count > Self.compactQuotaLimit {
                selection = Set(current).union([provider])
            }
        } else {
            selection.remove(provider)
        }
        compactQuotaSelection = selection
        defaults?.set(selection.map(\.rawValue).sorted(), forKey: Self.compactQuotaProvidersKey)
    }

    func toggleActivityChart() {
        isActivityChartExpanded.toggle()
        defaults?.set(isActivityChartExpanded, forKey: Self.activityChartKey)
    }

    func navigate(to page: IslandPage) {
        if page.isModelInformationPage && !self.page.isModelInformationPage {
            returnPage = self.page
        }
        self.page = page
    }

    func back() {
        if settingsMenu != nil {
            settingsMenu = nil
            return
        }
        switch page {
        case .modelInformation: page = returnPage
        default: page = .dashboard
        }
    }

    func toggleModelInformation() {
        if page.isModelInformationPage { back() }
        else { navigate(to: .modelInformation) }
    }

    func reset() {
        returnPage = .dashboard
        guard page != .dashboard else { return }
        page = .dashboard
    }
}
