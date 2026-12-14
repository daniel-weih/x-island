import Foundation

// Source-specific parser tests use deterministic choices. Production always invokes the model.
extension CodexArtificialAnalysis {
    static func fetchScores(_ models: [CodexModelConfiguration.CatalogModel],
                            load: (URL) async throws -> String) async throws -> Snapshot {
        fixtureSnapshot(try await collect(models, load: load))
    }

    static func parseScores(_ html: String, modelID: String, source: URL) throws -> [CodexModelConfiguration.AAScore] {
        let (version, rows) = try candidates(html, modelID: modelID, source: source)
        let snapshot = fixtureSnapshot(Evidence(version: version, rows: rows))
        try snapshot.requireComplete()
        return snapshot.scores
    }

    private static func fixtureSnapshot(_ evidence: Evidence) -> Snapshot {
        let choices = Dictionary(uniqueKeysWithValues: evidence.rows.enumerated().map { ($0.offset, $0.element.slug ?? nonEffortLabel) })
        return resolve(evidence, choices: choices, catalog: [])
    }
}

extension CodexConfigurationRefresh {
    struct PricingPages {
        var openAI: String
        var gemini: String
    }

    static func rates(_ pages: PricingPages, _ original: CodexModelConfiguration) throws -> [String: CodexModelConfiguration.Rate] {
        let result = original.retainingCodexModels()
        let google = Set(CodexModelConfiguration.antigravityModels.map(\.id))
        let ids = Set(result.models.map(\.id) + (result.knownCodexModelIDs ?? [])).subtracting(google)
        var prices = try openAIPrices(pages.openAI, matching: ids)
        for id in google { prices[id] = try geminiPrice(pages.gemini, modelID: id) }
        return prices
    }

    static func applyingPricing(_ pages: PricingPages, to original: CodexModelConfiguration,
                                now: Date = Date()) throws -> CodexModelConfiguration {
        try applyingRates(rates(pages, original), to: original, now: now, complete: true)
    }
}

extension CodexConfigurationService {
    convenience init(fileURL: URL, initialConfiguration: CodexModelConfiguration? = CodexModelConfiguration.bundled,
                     fetchPricing: @escaping () async throws -> CodexConfigurationRefresh.PricingPages,
                     listModels: @escaping () async throws -> [CodexModelConfiguration.CatalogModel],
                     fetchAA: @escaping ([CodexModelConfiguration.CatalogModel]) async throws -> CodexArtificialAnalysis.Snapshot,
                     readModelCache: @escaping () -> Data? = { nil }, clock: @escaping () -> Date) {
        self.init(fileURL: fileURL, initialConfiguration: initialConfiguration, refresh: { config in
            var update = CodexModelRefresh.Update()
            do { update.rates = try CodexConfigurationRefresh.rates(try await fetchPricing(), config) }
            catch { update.priceErrors = ["fixture"] }
            do { update.aa = .success(try await fetchAA(config.catalog ?? [])) }
            catch { update.aa = .failure(error) }
            return update
        }, listModels: listModels, readModelCache: readModelCache, clock: clock)
    }
}
