import AppKit
import Combine

@MainActor
final class CodexConfigurationService: ObservableObject {
    @Published private(set) var configuration: CodexModelConfiguration?
    @Published private(set) var isRefreshing = false
    @Published private(set) var error: String?
    @Published private(set) var catalogUnavailable = false
    enum AAUpdateIssue: Equatable { case retained, incomplete(models: [String]) }
    @Published private(set) var aaOnlyIssue: AAUpdateIssue?
    enum Storage { case readWrite, readOnly, inMemory }
    let fileURL: URL
    private let storage: Storage
    private let refresh: (CodexModelConfiguration) async throws -> CodexModelRefresh.Update
    private let listModels: () async throws -> [CodexModelConfiguration.CatalogModel]
    private let clock: () -> Date
    private var task: Task<Void, Never>?
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var needsScopeMigration = false
    private var pendingIntervalStart: Date?

    nonisolated static var defaultFileURL: URL {
        IslandDataMigration.configurationURL()
    }
    var refreshTarget: RefreshTarget { configuration?.refreshTarget ?? RefreshTarget() }
    var intervalDays: Int { configuration?.updateIntervalDays ?? 7 }
    private var intervalStart: Date? {
        if let start = pendingIntervalStart ?? configuration?.refreshIntervalStartedAt { return start }
        // Older configuration files only recorded success dates.
        guard let pricing = configuration?.pricingUpdatedAt, let catalog = configuration?.catalogUpdatedAt,
              let aa = configuration?.aaUpdatedAt else { return nil }
        return min(pricing, catalog, aa)
    }
    var nextUpdate: Date? { nextUpdate(afterDays: intervalDays) }
    func nextUpdate(afterDays days: Int) -> Date? {
        intervalStart?.addingTimeInterval(Double(days) * 86400)
    }

    init(storage: Storage = .readWrite, fileURL: URL = CodexConfigurationService.defaultFileURL,
         initialConfiguration: CodexModelConfiguration? = CodexModelConfiguration.bundled,
         refresh: @escaping (CodexModelConfiguration) async throws -> CodexModelRefresh.Update = { try await CodexModelRefresh.refresh($0) },
         listModels: @escaping () async throws -> [CodexModelConfiguration.CatalogModel] = CodexConfigurationRefresh.listModels,
         readModelCache: () -> Data? = CodexConfigurationRefresh.readModelCache,
         clock: @escaping () -> Date = Date.init) {
        self.storage = storage
        self.fileURL = fileURL
        self.refresh = refresh
        self.listModels = listModels
        self.clock = clock
        configuration = initialConfiguration
        if storage != .inMemory {
            var loadedConfiguration = false
            if FileManager.default.fileExists(atPath: fileURL.path) {
                do {
                    let data = try Data(contentsOf: fileURL)
                    configuration = try CodexModelConfiguration.decode(data)
                    let saved = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    needsScopeMigration = (saved?["unit"] as? String) != configuration?.unit || [
                        "subscriptionEstimates", "subscriptionMultipliers",
                        "fastPolicies", "ultrafastPolicies", "fastSpeeds", "speedUpdatedAt"
                    ]
                        .contains { saved?[$0] != nil }
                    loadedConfiguration = true
                }
                catch { self.error = "本地配置无效，使用内置配置 / Invalid local configuration; using bundled defaults" }
            }
            if let original = configuration {
                var scoped = original.addingMissingBundledPricing().retainingCodexModels()
                if loadedConfiguration, let catalog = scoped.catalog, let updatedAt = scoped.catalogUpdatedAt {
                    let reconciled = CodexConfigurationRefresh.reconcileCatalog(catalog, cacheData: readModelCache(),
                                                                                newerThan: updatedAt, now: clock())
                    if !reconciled.isEmpty { scoped.catalog = reconciled }
                }
                needsScopeMigration = loadedConfiguration && (
                    needsScopeMigration
                    || scoped.catalog != original.catalog
                    || scoped.models != original.models
                    || scoped.knownCodexModelIDs != original.knownCodexModelIDs)
                configuration = scoped
            }
        }
    }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                          object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
        checkIfDue()
        if !isRefreshing, needsScopeMigration || !FileManager.default.fileExists(atPath: fileURL.path), let configuration {
            do { try save(configuration) }
            catch {
                aaOnlyIssue = nil
                self.error = error.localizedDescription
            }
        }
    }
    func stop() {
        timer?.invalidate(); timer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        task?.cancel(); task = nil
        isRefreshing = false
    }
    func setRefreshModel(_ id: String?, for provider: IslandQuotaProvider = .codex,
                         options: [RefreshModelOption]? = nil) {
        let target = RefreshTarget(provider: provider, model: id)
        guard !isRefreshing, var updated = configuration, target != updated.refreshTarget, target.isValid else { return }
        let choices = options ?? (provider == .codex ? (updated.catalog ?? []).map(RefreshModelOption.codex) : [])
        let option = choices.first { $0.id == id }
        guard id == nil || option != nil else { return }
        updated.refreshProvider = provider
        updated.refreshModel = id
        updated.refreshModelName = provider == .codex ? nil : option?.displayName
        do { try save(updated) }
        catch { aaOnlyIssue = nil; self.error = error.localizedDescription }
    }

    func setIntervalDays(_ days: Int) {
        guard (1...365).contains(days), var updated = configuration else { return }
        updated.updateIntervalDays = days
        do {
            try save(updated)
            checkIfDue()
        } catch {
            aaOnlyIssue = nil
            self.error = error.localizedDescription
        }
    }

    func checkIfDue() {
        guard !isRefreshing, nextUpdate.map({ $0 <= clock() }) ?? true else { return }
        updateNow()
    }
    func updateNow() {
        guard !isRefreshing else { return }
        isRefreshing = true
        catalogUnavailable = false
        error = nil
        aaOnlyIssue = nil
        let startedAt = clock()
        if nextUpdate.map({ $0 <= startedAt }) ?? true {
            // A due attempt consumes this interval even if the app quits during I/O.
            pendingIntervalStart = startedAt
            if let configuration {
                do { try save(configuration) } catch { self.error = error.localizedDescription }
            }
        }
        task = Task { [weak self] in
            guard let self else { return }
            var failures: [String] = []
            var models: [CodexModelConfiguration.CatalogModel]?
            var result = CodexModelRefresh.Update()
            var aa: CodexArtificialAnalysis.Snapshot?
            var aaFailure: String?
            do { models = try CodexConfigurationRefresh.validatedCatalog(try await listModels()) }
            catch {
                guard !Task.isCancelled else { return }
                // Other CLIs can refresh the saved catalog and bundled Gemini models without Codex.
                if refreshTarget.provider == .codex { failures.append(error.localizedDescription) }
                else { catalogUnavailable = true }
            }
            guard !Task.isCancelled else { return }
            if var input = configuration {
                if let models { input.catalog = models }
                do { result = try await refresh(input) }
                catch { failures.append(error.localizedDescription) }
            }
            guard !Task.isCancelled else { return }
            if !result.priceErrors.isEmpty {
                failures.append("费率未核实 / Unverified prices · " + result.priceErrors.sorted().joined(separator: ", "))
            }
            do { aa = try result.aa?.get() }
            catch { aaFailure = "AA · " + error.localizedDescription }
            if var updated = configuration {
                // Read the latest configuration after I/O, so interval edits made in flight survive.
                if let models {
                    var candidate = updated.retainingCodexModels()
                    candidate.catalog = models
                    candidate.catalogUpdatedAt = clock()
                    do { updated = try CodexModelConfiguration.decode(JSONEncoder().encode(candidate)) }
                    catch { failures.append(CodexConfigurationRefresh.RefreshError.invalidCatalog.localizedDescription) }
                }
                if !result.rates.isEmpty {
                    do { updated = try CodexConfigurationRefresh.applyingRates(result.rates, to: updated, now: clock(),
                                                                              complete: result.priceErrors.isEmpty) }
                    catch { failures.append(error.localizedDescription) }
                }
                if let aa {
                    do { updated = try aa.applying(to: updated, at: clock()) }
                    catch { aaFailure = "AA · " + error.localizedDescription }
                }
                let complete = !result.rates.isEmpty && failures.isEmpty && aaFailure == nil && aa?.issues.isEmpty == true
                // Only a successful early manual refresh moves the existing automatic date.
                do { try save(updated, startingIntervalAt: complete ? startedAt : nil) }
                catch { failures.append(error.localizedDescription) }
            } else { failures.append("配置不可用 / Configuration unavailable") }
            if let aaFailure {
                if failures.isEmpty { aaOnlyIssue = .retained }
                failures.append(aaFailure)
            } else if let issues = aa?.issues, !issues.isEmpty {
                if failures.isEmpty { aaOnlyIssue = .incomplete(models: issues.map(\.model)) }
                failures.append(contentsOf: issues.map(\.description))
            }
            error = failures.isEmpty ? nil : failures.joined(separator: "\n")
            isRefreshing = false
            task = nil
        }
    }
    private func save(_ proposed: CodexModelConfiguration, startingIntervalAt newStart: Date? = nil) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var scoped = proposed.retainingCodexModels()
        scoped.refreshIntervalStartedAt = newStart ?? intervalStart
        let data = try encoder.encode(scoped)
        let valid = try CodexModelConfiguration.decode(data)
        if storage == .readWrite {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        }
        pendingIntervalStart = nil
        needsScopeMigration = false
        configuration = valid
    }
}
