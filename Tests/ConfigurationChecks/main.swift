import Foundation

@main
struct ConfigurationChecks {
    @MainActor
    static func main() async {
        do { try await runChecks() }
        catch {
            let label = CommandLine.arguments.contains("--live") ? "Live configuration check failed: " : "Configuration check failed: "
            FileHandle.standardError.write(Data((label + error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }

    @MainActor
    private static func runChecks() async throws {
        let navigation = IslandNavigation()
        navigation.toggleModelInformation()
        precondition(navigation.page == .modelInformation)
        navigation.toggleModelInformation()
        precondition(navigation.page == .dashboard)
        navigation.navigate(to: .islandSettings)
        for menu in [IslandSettingsMenu.refreshModel, .refreshInterval, .quotas, .display] {
            navigation.settingsMenu = menu
            navigation.back()
            precondition(navigation.page == .islandSettings && navigation.settingsMenu == nil)
        }
        navigation.settingsMenu = .refreshInterval
        navigation.toggleModelInformation()
        precondition(navigation.settingsMenu == nil)
        navigation.back()
        precondition(navigation.page == .islandSettings)
        navigation.settingsMenu = .refreshModel
        navigation.reset()
        precondition(navigation.page == .dashboard && navigation.settingsMenu == nil)
        navigation.navigate(to: .islandSettings)
        navigation.toggleModelInformation()
        navigation.reset()
        navigation.toggleModelInformation()
        navigation.back()
        precondition(navigation.page == .dashboard)
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        var base = try CodexModelConfiguration.decode(Data(contentsOf: root.appendingPathComponent("Sources/XIsland/Resources/ModelTokenPrices.json")))
        checkHeliumDefaults(base)
        // The following fixtures exercise historical AA versions.
        base.aaIndexVersion = nil
        base.aaScores = nil
        base.catalog = [
            .init(id: "gpt-6.1-sol", displayName: "GPT-6.1 Sol", reasoningEfforts: ["high"], serviceTiers: ["priority"]),
            .init(id: "gpt-6.1-terra", displayName: "GPT-6.1 Terra", reasoningEfforts: ["high"], serviceTiers: []),
            .init(id: "gpt-fixture", displayName: "GPT-Fixture", reasoningEfforts: ["high"], serviceTiers: ["fast"])
        ]
        let fixture = CodexConfigurationRefresh.PricingPages(
            openAI: try String(contentsOf: root.appendingPathComponent("Tests/ConfigurationChecks/pricing.md"), encoding: .utf8),
            gemini: try String(contentsOf: root.appendingPathComponent("Tests/ConfigurationChecks/gemini-pricing.md"), encoding: .utf8)
        )
        let aaFixture = try String(contentsOf: root.appendingPathComponent("Tests/ConfigurationChecks/aa.html"), encoding: .utf8)
        let aaSource = URL(string: "https://artificialanalysis.ai/models/releases/gpt-6-1-sol")!
        let aaScores = try CodexArtificialAnalysis.parseScores(aaFixture, modelID: "gpt-6.1-sol", source: aaSource)
        precondition(aaScores.map(\.effort) == ["low", "medium", "high", "xhigh", "max"])
        precondition(aaScores.first?.score == 34.8029244314559 && aaScores.last?.score == 54.6087338138148)
        precondition(aaScores.allSatisfy { $0.version == "v5.0.1" })
        let fixtureSnapshot = CodexArtificialAnalysis.Snapshot(version: "v5.0.1", scores: aaScores)
        let currentFixture = try String(contentsOf: root.appendingPathComponent("Tests/ConfigurationChecks/aa-current.html"), encoding: .utf8)
        let fixtures = base.catalog!
        func fetchSample(_ index: String, pages: [String: String]) async throws -> CodexArtificialAnalysis.Snapshot {
            try await CodexArtificialAnalysis.fetchScores(fixtures) { url in
                if url == CodexArtificialAnalysis.modelsURL { return index }
                guard let page = pages[url.path] else { throw URLError(.timedOut) }
                return page
            }
        }
        let solPath = "/models/gpt-6-1-sol"
        let oldSample = try await fetchSample(aaFixture, pages: [solPath: aaFixture])
        precondition(oldSample.issues.isEmpty && oldSample.scores.map(\.score) == aaScores.map(\.score))
        let newSample = try await fetchSample(currentFixture, pages: [solPath: currentFixture])
        precondition(newSample.version == "v5.0.2" && newSample.scores.map(\.score) == [54.6592388643199])
        try await checkNewAAEfforts(root: root, base: base)
        let neonPath = "/models/gemini-4-neon"
        let neonPage = currentFixture.replacingOccurrences(of: "gpt-6-1-sol", with: "gemini-4-neon")
            .replacingOccurrences(of: "GPT-6.1 Sol", with: "Gemini 4 Neon")
            .replacingOccurrences(of: "openai", with: "google")
            .replacingOccurrences(of: "Max", with: "Xhigh")
            .replacingOccurrences(of: "max", with: "xhigh")
            .replacingOccurrences(of: "54.6592388643199", with: "42.125")
        let sameNameWrongProvider = neonPage.replacingOccurrences(of: "google", with: "openai")
            .replacingOccurrences(of: "42.125", with: "81")
        let mixedProviders = try await fetchSample(
            currentFixture + neonPage + sameNameWrongProvider,
            pages: [solPath: currentFixture, neonPath: neonPage + sameNameWrongProvider]
        )
        precondition(mixedProviders.issues.isEmpty && mixedProviders.version == newSample.version)
        let googleScores = mixedProviders.scores.filter { $0.model == "gemini-4-neon" }
        precondition(googleScores.count == 1 && googleScores.first?.effort == "xhigh" && googleScores.first?.score == 42.125)
        precondition(mixedProviders.scores.filter { $0.model == "gpt-6.1-sol" } == newSample.scores)
        let heliumPage = neonPage.replacingOccurrences(of: "gemini-4-neon", with: "gemini-helium")
            .replacingOccurrences(of: "Gemini 4 Neon", with: "Gemini Helium")
            .replacingOccurrences(of: "xhigh", with: "minimal").replacingOccurrences(of: "Xhigh", with: "Minimal")
            .replacingOccurrences(of: #"\"level\":60"#, with: #"\"level\":10"#)
        let wrongScore = heliumPage.replacingOccurrences(of: "42.125", with: "81")
        let heliumVariants = heliumPage + wrongScore.replacingOccurrences(of: "google", with: "openai")
            + wrongScore.replacingOccurrences(of: "gemini-helium", with: "gemini-4-helium")
            + wrongScore.replacingOccurrences(of: "Gemini Helium", with: "Gemini Hydrogen")
        let helium = try await fetchSample(heliumVariants, pages: ["/models/gemini-helium": heliumVariants])
        precondition(helium.issues.isEmpty && helium.scores.count == 1)
        precondition(helium.scores[0].model == "gemini-helium" && helium.scores[0].effort == "minimal")
        precondition(helium.scores[0].score == 42.125 && helium.scores[0].effortLevel == 10)
        let levels = ["minimal", "low", "medium", "high", "xhigh"]
        let allLevels = levels.enumerated().map { i, effort in
            heliumPage.replacingOccurrences(of: "minimal", with: effort)
                .replacingOccurrences(of: "Minimal", with: effort.capitalized)
                .replacingOccurrences(of: #"\"level\":10"#, with: #"\"level\":\#((i + 1) * 10)"#)
                .replacingOccurrences(of: "42.125", with: String(20 + i))
        }.joined()
        let fullHelium = try await fetchSample(heliumPage, pages: ["/models/gemini-helium": allLevels])
        precondition(fullHelium.issues.isEmpty && fullHelium.scores.map(\.effort) == levels)
        precondition(fullHelium.scores.compactMap(\.score) == [20, 21, 22, 23, 24])
        let allCached = try fullHelium.applying(to: base, at: Date())
        let fewer = try helium.applying(to: allCached, at: Date())
        precondition(fewer.aaScores == helium.scores)
        let failedHelium = try await fetchSample(heliumPage + currentFixture, pages: [solPath: currentFixture])
        let retainedHelium = try failedHelium.applying(to: allCached, at: Date())
        precondition(retainedHelium.aaScores?.filter { $0.model == "gemini-helium" } == fullHelium.scores)
        let nextPage = currentFixture.replacingOccurrences(of: "v5.0.2", with: "v5.0.10")
        let retiredDefinition = nextPage.replacingOccurrences(of: "false", with: "true")
        let activeIndex = try await fetchSample(currentFixture + retiredDefinition, pages: [solPath: currentFixture + retiredDefinition])
        precondition(activeIndex.version == newSample.version && activeIndex.scores == newSample.scores)
        let terraPage = currentFixture.replacingOccurrences(of: "gpt-6-1-sol", with: "gpt-6-1-terra")
            .replacingOccurrences(of: "GPT-6.1 Sol", with: "GPT-6.1 Terra")
        // A selection of effort rows omits the previous releases in the comparison table.
        let featured = #"<script>self.__next_f.push([1,"1:[{\"name\":\"Artificial Analysis Intelligence Index v5.0.2\",\"shortName\":\"Artificial Analysis Intelligence Index\"},{\"initialModels\":[{\"name\":\"GPT-6.1 Sol (Max)\",\"creator\":{\"slug\":\"openai\"},\"releaseDate\":\"2026-09-29\",\"release\":{\"slug\":\"gpt-6-1-sol\",\"name\":\"GPT-6.1 Sol\"}}]}]\n"])</script>"#
        let sitemap = """
        <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
          <url><loc>https://artificialanalysis.ai/models/gpt-6-1-terra</loc></url>
          <url><loc>https://artificialanalysis.ai/models/gpt-fixture-special</loc></url>
          <url><loc>https://example.org/models/gpt-fixture</loc></url>
        </urlset>
        """
        let discovered = try await fetchSample(featured, pages: [
            solPath: currentFixture, "/sitemap.xml": sitemap, "/models/gpt-6-1-terra": terraPage
        ])
        try discovered.requireComplete()
        precondition(discovered.scores.map(\.model) == ["gpt-6.1-sol", "gpt-6.1-terra"])
        let noMap = try await fetchSample(featured, pages: [solPath: currentFixture])
        precondition(noMap.scores == newSample.scores && noMap.issues.contains { $0.model == "gpt-6.1-terra" })
        let twoReleases = nextPage + terraPage
        let mixed = try await fetchSample(twoReleases, pages: [solPath: nextPage, "/models/gpt-6-1-terra": terraPage])
        precondition(mixed.version == "v5.0.10" && mixed.scores.map(\.model) == ["gpt-6.1-sol"])
        precondition(mixed.issues.map(\.model) == ["gpt-6.1-terra"] && mixed.issues[0].versionMismatch)
        let partial = try await fetchSample(twoReleases, pages: [solPath: nextPage])
        precondition(partial.version == mixed.version && partial.scores == mixed.scores && partial.issues.count == 1)
        let ambiguous = try await fetchSample(twoReleases, pages: [solPath: nextPage + currentFixture])
        precondition(ambiguous.version == mixed.version && ambiguous.scores.isEmpty && ambiguous.issues.count == 2)
        let noValues = try await fetchSample(currentFixture, pages: [solPath: currentFixture.replacingOccurrences(of: "54.6592388643199", with: "null")])
        precondition(noValues.version == "v5.0.2" && noValues.scores.count == 1 && noValues.scores[0].score == nil && noValues.issues.isEmpty)
        let terraPath = "/models/gpt-6-1-terra"
        let sameIndex = currentFixture + terraPage
        let full = try await fetchSample(sameIndex, pages: [solPath: currentFixture, terraPath: terraPage])
        let solNull = currentFixture.replacingOccurrences(of: "54.6592388643199", with: "null")
        let terraTimeout = try await fetchSample(sameIndex, pages: [solPath: solNull])
        let allTimedOut = try await fetchSample(sameIndex, pages: [:])
        let splitVersions = try await fetchSample(sameIndex, pages: [solPath: currentFixture,
            terraPath: terraPage.replacingOccurrences(of: "v5.0.2", with: "v5.0.10")])
        let unlisted = currentFixture.replacingOccurrences(of: "GPT-6.1 Sol", with: "Example Model")
            .replacingOccurrences(of: "gpt-6-1-sol", with: "example-model")
        let noCoverage = try await fetchSample(unlisted, pages: [:])
        precondition(noCoverage.scores.isEmpty && noCoverage.issues.isEmpty)
        let otherCreator = try await fetchSample(currentFixture.replacingOccurrences(of: "openai", with: "example-creator"), pages: [:])
        precondition(otherCreator.scores.isEmpty && otherCreator.issues.isEmpty)
        try noCoverage.requireComplete()
        try noValues.requireComplete()
        for incomplete in [terraTimeout, allTimedOut, splitVersions, ambiguous] {
            do { try incomplete.requireComplete(); fatalError("Incomplete AA check reported success") }
            catch {}
        }
        let brokenRelease = currentFixture.replacingOccurrences(of: "releaseDate", with: "unknownField")
        for brokenIndex in [brokenRelease, brokenRelease + terraPage] {
            do {
                _ = try await fetchSample(brokenIndex, pages: [terraPath: terraPage])
                fatalError("Unreadable AA directory accepted")
            } catch {}
        }
        do {
            _ = try await fetchSample(currentFixture.replacingOccurrences(of: "v5.0.2", with: "unknown"), pages: [solPath: nextPage])
            fatalError("Unconfirmed index version accepted")
        } catch {}
        for invalid in ["<html>Unavailable</html>", aaFixture.replacingOccurrences(of: "34.8029244314559", with: "-1"),
                        aaFixture.replacingOccurrences(of: "34.8029244314559", with: "true"),
                        aaFixture.replacingOccurrences(of: "v5.0.1", with: "unknown"),
                        aaFixture.replacingOccurrences(of: "GPT-6.1 Sol", with: "GPT-6 Sol")] {
            do { _ = try CodexArtificialAnalysis.parseScores(invalid, modelID: "gpt-6.1-sol", source: aaSource); fatalError("Invalid AA page accepted") }
            catch {}
        }
        let unscored = try CodexArtificialAnalysis.parseScores(aaFixture.replacingOccurrences(of: "34.8029244314559", with: "null"), modelID: "gpt-6.1-sol", source: aaSource)
        precondition(unscored.first?.score == nil)
        let nonReasoning = try CodexArtificialAnalysis.parseScores(aaFixture.replacingOccurrences(of: "(Low)", with: "(Non-reasoning)"), modelID: "gpt-6.1-sol", source: aaSource)
        precondition(nonReasoning.first?.effort == "none" && nonReasoning.first?.score == aaScores.first?.score)
        let newSuffix = try CodexArtificialAnalysis.parseScores(aaFixture.replacingOccurrences(of: "(Low)", with: "(Future-2)"), modelID: "gpt-6.1-sol", source: aaSource)
        precondition(newSuffix.first { $0.effort == "future-2" }?.score == aaScores.first?.score)
        var mixedCache = base
        mixedCache.aaScores = aaScores + mixed.scores
        let legacyCache = try CodexModelConfiguration.decode(JSONEncoder().encode(mixedCache))
        precondition(legacyCache.aaIndexVersion == mixed.version && legacyCache.aaScores == mixed.scores)
        mixedCache.aaIndexVersion = mixed.version
        do {
            _ = try CodexModelConfiguration.decode(JSONEncoder().encode(mixedCache))
            fatalError("Mismatched score versions accepted")
        } catch {}
        var aaTable = base
        let googleIDs = ["gemini-4-neon", "gemini-4-carbon", "gemini-helium", "gemini-4-hydrogen"]
        let googlePriceOrder = ["gemini-4-carbon", "gemini-4-neon", "gemini-helium", "gemini-4-hydrogen"]
        aaTable.catalog = ["gpt-6.9-sol", "gpt-6.10-sol", "gpt-6-terra", "gpt-6-luna"].map {
            .init(id: $0, displayName: $0, reasoningEfforts: ["low", "high"], serviceTiers: [])
        }
        let previousSol = ["gpt-6.9-sol"]
        precondition(aaTable.aaModels.map(\.id) == ["gpt-6.10-sol", "gpt-6-terra", "gpt-6-luna"] + googleIDs + previousSol)
        precondition(aaTable.aaModels.filter(\.isPreviousVersion).map(\.id) == previousSol)
        func score(_ model: String, _ effort: String, _ value: Double?) -> CodexModelConfiguration.AAScore {
            .init(model: model, effort: effort, score: value, version: "v5.0.1", source: aaSource.absoluteString)
        }
        aaTable.aaScores = [score("gpt-6.9-sol", "max", 95), score("gpt-6.10-sol", "max", nil),
                            score("gpt-6.10-sol", "high", 90), score("gpt-6-terra", "max", 50),
                            score("gpt-6-luna", "max", 55)]
        precondition(aaTable.aaModels.map(\.id) == ["gpt-6-luna", "gpt-6-terra", "gpt-6.10-sol"] + googleIDs + previousSol)
        aaTable.aaScores = [score("gpt-6-terra", "max", 50), score("gpt-6-luna", "max", 50)]
        let latest = ["gpt-6-terra", "gpt-6-luna", "gpt-6.10-sol"]
        precondition(aaTable.aaModels.map(\.id) == latest + googleIDs + previousSol)
        aaTable.catalog! += ["gpt-5-sol", "gpt-5-terra", "gpt-5-luna", "gpt-6-sol"].map {
            .init(id: $0, displayName: $0, reasoningEfforts: ["max"], serviceTiers: [])
        }
        aaTable.aaScores! += [score("gpt-6.9-sol", "high", 99), score("gpt-5-sol", "max", 60),
                              score("gpt-5-terra", "max", 90), score("gpt-5-luna", "max", 60)]
        let previous = ["gpt-5-terra", "gpt-5-luna", "gpt-6.9-sol"]
        precondition(aaTable.aaModels.map(\.id) == latest + googleIDs + previous)
        precondition(aaTable.pricingModels.map(\.id) == latest + googlePriceOrder + previous)
        for rows in [aaTable.aaModels, aaTable.pricingModels] {
            precondition(rows.filter(\.isPreviousVersion).map(\.id) == previous)
        }
        precondition(aaTable.rate(for: "gpt-6-sol") != nil)
        // A newly listed version moves its predecessor below every provider, even before AA scores arrive.
        var comparison = base
        comparison.catalog = ["gpt-6.2-astra", "gpt-6-astra", "gpt-6.3-astra", "gpt-6.2-sol", "gpt-fixture"].map {
            .init(id: $0, displayName: $0, reasoningEfforts: ["max"], serviceTiers: [])
        }
        comparison.aaScores = [score("gpt-6.2-astra", "max", 62.2)]
        for rows in [comparison.aaModels, comparison.pricingModels] {
            precondition(rows.filter(\.isPreviousVersion).map(\.id) == ["gpt-6.2-astra"])
            precondition(rows.last?.id == "gpt-6.2-astra" && !rows.contains { $0.id == "gpt-6-astra" })
            precondition(rows.prefix(3).map(\.id) == ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-fixture"])
        }
        comparison.catalog?.append(.init(id: "gpt-6.4-astra", displayName: "New", reasoningEfforts: [], serviceTiers: []))
        for rows in [comparison.aaModels, comparison.pricingModels] {
            precondition(rows.filter(\.isPreviousVersion).map(\.id) == ["gpt-6.3-astra"])
            precondition(rows.last?.id == "gpt-6.3-astra" && !rows.contains { $0.id == "gpt-6.2-astra" })
        }
        let now = ISO8601DateFormatter().date(from: "2026-11-02T08:00:00Z")!
        let cacheData = Data(#"{"fetched_at":"2026-11-02T08:00:00.000Z","models":[{"slug":"gpt-6.1-sol","visibility":"list"},{"slug":"gpt-hidden","visibility":"hide"},{"slug":"gpt-cache-only","visibility":"list"}]}"#.utf8)
        var staleCatalog = base
        staleCatalog.catalog! += [
            .init(id: "gpt-5.5", displayName: "GPT-5.5", reasoningEfforts: ["high"], serviceTiers: ["priority"]),
            .init(id: "gpt-hidden", displayName: "Hidden", reasoningEfforts: ["high"], serviceTiers: ["priority"])
        ]
        staleCatalog.aaScores = [score("gpt-5.5", "high", 99), score("gpt-6.1-sol", "high", 50)]
        staleCatalog.catalogUpdatedAt = now.addingTimeInterval(-60)
        let reconciled = CodexConfigurationRefresh.reconcileCatalog(staleCatalog.catalog!, cacheData: cacheData,
            newerThan: staleCatalog.catalogUpdatedAt!, now: now)
        precondition(reconciled == [base.catalog![0]])
        for unusableCache in [nil, Data("{}".utf8), Data(#"{"fetched_at":"2026-11-02T08:00:00Z","models":[]}"#.utf8)] as [Data?] {
            precondition(CodexConfigurationRefresh.reconcileCatalog(staleCatalog.catalog!, cacheData: unusableCache,
                newerThan: .distantPast, now: now) == staleCatalog.catalog)
        }
        precondition(CodexConfigurationRefresh.reconcileCatalog(staleCatalog.catalog!, cacheData: cacheData,
            newerThan: now.addingTimeInterval(1), now: now) == staleCatalog.catalog)
        precondition(CodexConfigurationRefresh.reconcileCatalog(staleCatalog.catalog!, cacheData: cacheData,
            newerThan: .distantPast, now: now.addingTimeInterval(-1)) == staleCatalog.catalog)
        let updated = try CodexConfigurationRefresh.applyingPricing(fixture, to: base, now: now)
        precondition(updated.rate(for: "gpt-6.1-terra")?.cachedInput == 0.05)
        precondition(updated.rate(for: "gpt-unlisted-fixture") == nil)
        precondition(updated.rate(for: "gpt-5.4-mini") == .init(input: 0.75, cachedInput: 0.075, output: 4.50))
        precondition(updated.rate(for: "gemini-4-neon") == .init(input: 3, cachedInput: 0.15, output: 15))
        precondition(updated.rate(for: "gemini-4-carbon") == .init(input: 4, cachedInput: 0.20, output: 20))
        precondition(updated.rate(for: "gemini-helium") == .init(input: 1.50, cachedInput: 0.075, output: 7.50))
        precondition(updated.rate(for: "gemini-4-hydrogen") == .init(input: 1.50, cachedInput: 0.075, output: 7.50))
        let newGoogle = """
        ## Gemini 4 Neon {#gemini-4-neon}

        Standard

        <table><thead><tr><th>Feature</th><th>Free Tier</th><th>Paid Tier, per 1M tokens in USD</th></tr></thead>
        <tbody>
        <tr><th>Input price</th><th>Not available</th><th>$4.25</th></tr>
        <tr><td>Output price (including thinking tokens)</td><td>Not available</td><td>$16.00</td></tr>
        <tr><td>Context caching price</td><td>Not available</td><td>$0.15
        Implicit caching only (explicit caching is not supported).</td></tr>
        </tbody></table>
        """
        let otherSections = String(fixture.gemini[fixture.gemini.range(of: "## Gemini 4 Carbon")!.lowerBound...])
        func withGoogleTable(_ table: String) throws -> CodexModelConfiguration {
            try CodexConfigurationRefresh.applyingPricing(
                .init(openAI: fixture.openAI, gemini: table + "\n\n" + otherSections), to: base, now: now)
        }
        let parsedHTML = try withGoogleTable(newGoogle)
        precondition(parsedHTML.rate(for: "gemini-4-neon") == .init(input: 4.25, cachedInput: 0.15, output: 16))
        for invalid in [newGoogle.replacingOccurrences(of: "Standard", with: "Batch"),
                        newGoogle.replacingOccurrences(of: "1M tokens in USD", with: "1K tokens in USD"),
                        newGoogle.replacingOccurrences(of: "$0.15", with: "missing")] {
            do { _ = try withGoogleTable(invalid); fatalError("Invalid Gemini pricing accepted") }
            catch {}
        }
        var repricedGemini = fixture
        repricedGemini.gemini = fixture.gemini.replacingOccurrences(of: "* $7.50", with: "* $25.00")
        let repriced = try CodexConfigurationRefresh.applyingPricing(repricedGemini, to: updated, now: now)
        precondition(repriced.pricingModels.suffix(4).map(\.id) == ["gemini-4-hydrogen", "gemini-4-carbon", "gemini-4-neon", "gemini-helium"])
        precondition(updated.fastModels.map(\.id) == ["gpt-6.1-sol", "gpt-fixture"])
        let groupedNow = ISO8601DateFormatter().date(from: "2026-11-19T08:00:00Z")!
        var newCatalog = base
        newCatalog.catalog! += ["gpt-6.2-astra", "gpt-6.2-sol"].map {
            .init(id: $0, displayName: $0, reasoningEfforts: ["max"], serviceTiers: ["priority"])
        }
        let standardUpdate = try CodexConfigurationRefresh.applyingPricing(fixture, to: newCatalog, now: groupedNow)
        precondition(standardUpdate.rate(for: "gpt-6.2-astra") == .init(input: 8, cachedInput: 0.40, output: 40))
        precondition(standardUpdate.rate(for: "gpt-6.2-sol") == .init(input: 2, cachedInput: 0.10, output: 10))
        var missingTokenRateCell = fixture
        missingTokenRateCell.openAI = fixture.openAI.replacingOccurrences(of: "| $0.40 | $16.00", with: "| $16.00")
        var futurePages = fixture
        futurePages.openAI = fixture.openAI.replacingOccurrences(of: "gpt-unlisted-fixture", with: "gpt-fixture")
        let future = try CodexConfigurationRefresh.applyingPricing(futurePages, to: base, now: now)
        precondition(future.rate(for: "gpt-fixture") == .init(input: 4, cachedInput: nil, output: 20))
        var retired = future
        retired.catalog = []
        retired = retired.retainingCodexModels()
        precondition(retired.rate(for: "gpt-fixture")?.input == 4 && retired.fastModels.isEmpty)
        precondition(updated.rate(for: "gpt-5.3-codex") == base.rate(for: "gpt-5.3-codex"))
        let invalidOpenAIPages = ["<html>Sign in</html>",
                                 fixture.openAI.replacingOccurrences(of: "$8.00", with: "-$8.00"),
                                 fixture.openAI.replacingOccurrences(of: "Prices per 1M tokens.", with: "Credits per 1M tokens.")]
        for badHelium in [fixture.gemini.replacingOccurrences(of: "<td>$0.075", with: "<td>Unavailable"),
                          fixture.gemini.replacingOccurrences(of: "\nStandard\n", with: "\nPriority\n")] {
            precondition((try? CodexConfigurationRefresh.geminiPrice(badHelium, modelID: "gemini-helium")) == nil)
        }
        let missingGeminiCache = fixture.gemini.replacingOccurrences(of: "* $0.075", with: "* Unknown")
        let invalidPages = invalidOpenAIPages.map { CodexConfigurationRefresh.PricingPages(openAI: $0, gemini: fixture.gemini) }
            + [missingTokenRateCell, .init(openAI: fixture.openAI, gemini: missingGeminiCache)]
        for invalid in invalidPages {
            do {
                _ = try CodexConfigurationRefresh.applyingPricing(invalid, to: base)
                fatalError("Invalid source accepted")
            } catch {}
        }
        // Previously saved speed fields are ignored without discarding rates or AA scores.
        var legacy = base
        legacy.aaScores = aaScores
        legacy.aaUpdatedAt = now
        var legacyJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as! [String: Any]
        legacyJSON["fastSpeeds"] = [["family": "gpt-5.6", "multiplier": 1.5]]
        legacyJSON["speedUpdatedAt"] = now.timeIntervalSinceReferenceDate
        let compatible = try CodexModelConfiguration.decode(JSONSerialization.data(withJSONObject: legacyJSON))
        precondition(compatible.aaScores == aaScores && compatible.rate(for: "gpt-6.1-sol") == base.rate(for: "gpt-6.1-sol"))
        let resaved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(compatible)) as! [String: Any]
        precondition(resaved["fastSpeeds"] == nil && resaved["speedUpdatedAt"] == nil)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("island-configuration-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("config.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let support = folder.appendingPathComponent("Application Support")
        let previousConfig = support.appendingPathComponent(PreviousIslandIdentity.storageName)
            .appendingPathComponent("CodexConfiguration.json")
        try FileManager.default.createDirectory(at: previousConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        var savedConfiguration = base
        savedConfiguration.updateIntervalDays = 13
        savedConfiguration.refreshIntervalStartedAt = now
        let savedBytes = try JSONEncoder().encode(savedConfiguration)
        try savedBytes.write(to: previousConfig)
        let readOnlyURL = IslandDataMigration.configurationURLForLaunch(in: support, allowMigration: false)
        let readOnly = CodexConfigurationService(storage: .readOnly, fileURL: readOnlyURL,
                                                 readModelCache: { nil }, clock: { now })
        precondition(readOnlyURL.path == previousConfig.path && readOnly.intervalDays == 13)
        readOnly.start()
        readOnly.setIntervalDays(14)
        readOnly.stop()
        let previousBytes = try Data(contentsOf: previousConfig)
        precondition(readOnly.intervalDays == 14 && previousBytes == savedBytes)
        let newConfig = IslandDataMigration.configurationURL(in: support)
        precondition(!FileManager.default.fileExists(atPath: newConfig.path))

        // The old credit cache must migrate without ever displaying credits as dollars.
        var oldCredits = legacyJSON
        oldCredits["schemaVersion"] = 1
        oldCredits["unit"] = "credits_per_million_tokens"
        oldCredits["sources"] = ["https://learn.chatgpt.com/docs/pricing"]
        oldCredits["models"] = [["id": "gpt-6.1-sol", "verifiedOn": "2026-11-02",
                                 "rate": ["input": 50, "cachedInput": 2.5, "output": 250]]]
        oldCredits["updateIntervalDays"] = 13
        oldCredits["pricingUpdatedAt"] = now.timeIntervalSinceReferenceDate
        oldCredits["catalogUpdatedAt"] = now.timeIntervalSinceReferenceDate
        var oldCreditsWithCurrentIndex = oldCredits
        oldCreditsWithCurrentIndex["aaScores"] = []
        oldCreditsWithCurrentIndex["aaIndexVersion"] = "v5.1"
        let migratedCurrent = try CodexModelConfiguration.decode(JSONSerialization.data(withJSONObject: oldCreditsWithCurrentIndex))
        precondition(migratedCurrent.aaScores?.filter { $0.model == "gemini-helium" }.count == 5)
        let legacyPricesFile = folder.appendingPathComponent("old-credits.json")
        try JSONSerialization.data(withJSONObject: oldCredits).write(to: legacyPricesFile)
        let migratedPrices = CodexConfigurationService(fileURL: legacyPricesFile, readModelCache: { nil }, clock: { now })
        precondition(migratedPrices.configuration?.rate(for: "gpt-6.1-sol")?.input == 2)
        precondition(migratedPrices.configuration?.rate(for: "gemini-4-hydrogen")?.cachedInput == 0.075)
        precondition(migratedPrices.configuration?.catalog == base.catalog && migratedPrices.configuration?.aaScores == aaScores)
        precondition(migratedPrices.nextUpdate == now.addingTimeInterval(13 * 86400))
        migratedPrices.start()
        migratedPrices.stop()
        let savedMigration = try JSONSerialization.jsonObject(with: Data(contentsOf: legacyPricesFile)) as? [String: Any]
        precondition(savedMigration?["unit"] as? String == "usd_per_million_tokens")
        precondition(savedMigration?["pricingUpdatedAt"] == nil)

        var oldPricing = newCatalog
        oldPricing.models.removeAll { $0.id.hasPrefix("gpt-6.2-") }
        oldPricing.pricingUpdatedAt = groupedNow
        oldPricing.catalogUpdatedAt = groupedNow
        oldPricing.aaUpdatedAt = groupedNow
        let upgradeFile = folder.appendingPathComponent("old-pricing.json")
        try JSONEncoder().encode(oldPricing).write(to: upgradeFile)
        let upgraded = CodexConfigurationService(fileURL: upgradeFile, readModelCache: { nil }, clock: { groupedNow })
        precondition(upgraded.configuration?.rate(for: "gpt-6.2-sol")?.input == 2)
        upgraded.start()
        upgraded.stop()
        var equalCountUpgrade = try CodexModelConfiguration.decode(Data(contentsOf: upgradeFile))
        let lunaRate = equalCountUpgrade.rate(for: "gpt-6-luna")!
        equalCountUpgrade.models.removeAll { $0.id == "gpt-6-luna" }
        equalCountUpgrade.models.append(.init(id: "gpt-unlisted-fixture", verifiedOn: "2026-11-19", rate: lunaRate))
        try JSONEncoder().encode(equalCountUpgrade).write(to: upgradeFile)
        let equalCountService = CodexConfigurationService(fileURL: upgradeFile, readModelCache: { nil }, clock: { groupedNow })
        equalCountService.start()
        equalCountService.stop()
        let equalCountSaved = try CodexModelConfiguration.decode(Data(contentsOf: upgradeFile))
        precondition(equalCountSaved.models.count == equalCountUpgrade.models.count)
        precondition(equalCountSaved.rate(for: "gpt-6-luna") == lunaRate)
        precondition(equalCountSaved.rate(for: "gpt-unlisted-fixture") == nil)

        let aaFile = folder.appendingPathComponent("aa-refresh.json")
        var nextAA: Result<CodexArtificialAnalysis.Snapshot, Error> = .success(full)
        var syncTime = now
        let partialService = CodexConfigurationService(fileURL: aaFile, fetchPricing: { fixture },
            listModels: { fixtures }, fetchAA: { _ in try nextAA.get() }, readModelCache: { nil }, clock: { syncTime })
        func refreshAA(_ result: Result<CodexArtificialAnalysis.Snapshot, Error>) async throws -> CodexModelConfiguration {
            syncTime.addTimeInterval(60)
            nextAA = result
            partialService.updateNow()
            try await wait(partialService)
            return try CodexModelConfiguration.decode(Data(contentsOf: aaFile))
        }
        let fullCache = try await refreshAA(.success(full))
        let hybrid = try await refreshAA(.success(terraTimeout))
        precondition(hybrid.aaScores == noValues.scores + full.scores.filter { $0.model == "gpt-6.1-terra" })
        precondition(hybrid.aaUpdatedAt == syncTime && fullCache.aaUpdatedAt != hybrid.aaUpdatedAt)
        precondition(partialService.aaOnlyIssue == .incomplete(models: ["gpt-6.1-terra"])
                     && partialService.error?.contains("gpt-6.1-terra") == true)
        for failure: Result<CodexArtificialAnalysis.Snapshot, Error> in [.success(allTimedOut), .failure(URLError(.timedOut))] {
            let retained = try await refreshAA(failure)
            precondition(partialService.aaOnlyIssue == .retained && retained.aaUpdatedAt == hybrid.aaUpdatedAt)
            precondition(retained.aaScores == hybrid.aaScores && retained.pricingUpdatedAt == syncTime)
        }
        let partialCache = try await refreshAA(.success(partial))
        precondition(partialCache.aaIndexVersion == partial.version && partialCache.aaScores == partial.scores)
        for conflict in [splitVersions, noCoverage] {
            let retained = try await refreshAA(.success(conflict))
            precondition(partialService.aaOnlyIssue == .retained && retained.aaIndexVersion == partial.version)
            precondition(retained.aaScores == partial.scores && retained.aaUpdatedAt == partialCache.aaUpdatedAt)
        }
        let confirmedRollback = try await refreshAA(.success(full))
        precondition(partialService.error == nil && confirmedRollback.aaIndexVersion == full.version && confirmedRollback.aaScores == full.scores)
        let notCovered = try await refreshAA(.success(noCoverage))
        precondition(partialService.error == nil && notCovered.aaScores == [] && notCovered.aaUpdatedAt == syncTime)
        let nullScores = try await refreshAA(.success(noValues))
        precondition(partialService.error == nil && nullScores.aaScores == noValues.scores && nullScores.aaUpdatedAt == syncTime)
        _ = try await refreshAA(.failure(URLError(.timedOut)))
        precondition(partialService.aaOnlyIssue == .retained)
        try FileManager.default.moveItem(at: aaFile, to: folder.appendingPathComponent("saved-aa-refresh.json"))
        try FileManager.default.createDirectory(at: aaFile, withIntermediateDirectories: false)
        partialService.setIntervalDays(14)
        precondition(partialService.intervalDays == 7 && partialService.error != nil && partialService.aaOnlyIssue == nil)
        partialService.stop()
        let migratedFile = folder.appendingPathComponent("stale-catalog.json")
        try JSONEncoder().encode(staleCatalog).write(to: migratedFile)
        let migratedCatalog = CodexConfigurationService(fileURL: migratedFile,
            fetchPricing: { fixture }, listModels: { reconciled }, fetchAA: { _ in throw CodexConfigurationRefresh.RefreshError.invalidAA },
            readModelCache: { cacheData }, clock: { now })
        precondition(migratedCatalog.configuration?.pricingModels.map(\.id) == ["gpt-6.1-sol"] + googlePriceOrder)
        precondition(migratedCatalog.configuration?.aaModels.map(\.id) == ["gpt-6.1-sol"] + googleIDs)
        precondition(migratedCatalog.configuration?.fastModels.map(\.id) == ["gpt-6.1-sol"])
        precondition(migratedCatalog.configuration?.rate(for: "gpt-5.5") == base.rate(for: "gpt-5.5"))
        migratedCatalog.start()
        try await wait(migratedCatalog)
        migratedCatalog.stop()
        let migratedReadback = try CodexModelConfiguration.decode(Data(contentsOf: migratedFile))
        precondition(migratedReadback.catalog == reconciled && migratedReadback.aaScores == staleCatalog.aaScores)
        precondition(migratedReadback.rate(for: "gpt-5.5") == base.rate(for: "gpt-5.5"))
        let catalog = [CodexModelConfiguration.CatalogModel(id: "gpt-fixture", displayName: "Fixture", reasoningEfforts: ["high"], serviceTiers: ["fast"])]
        let disjoint = CodexConfigurationRefresh.reconcileCatalog(catalog, cacheData: cacheData,
            newerThan: now.addingTimeInterval(-60), now: now)
        precondition(disjoint.isEmpty)
        var lastCatalog = nullScores
        lastCatalog.catalog = catalog
        lastCatalog.catalogUpdatedAt = now.addingTimeInterval(-60)
        let catalogFile = folder.appendingPathComponent("last-catalog.json")
        try JSONEncoder().encode(lastCatalog).write(to: catalogFile)
        let restartWithDisjointCache = CodexConfigurationService(fileURL: catalogFile, readModelCache: { cacheData }, clock: { now })
        precondition(restartWithDisjointCache.configuration?.catalog == catalog)
        let invalidModel = CodexModelConfiguration.CatalogModel(id: "bad id", displayName: "Invalid", reasoningEfforts: [], serviceTiers: [])
        for invalid in [disjoint, catalog + catalog, [invalidModel]] {
            try JSONEncoder().encode(nullScores).write(to: catalogFile)
            syncTime.addTimeInterval(60)
            let invalidCatalog = CodexConfigurationService(fileURL: catalogFile, fetchPricing: { fixture },
                listModels: { invalid }, fetchAA: { models in
                    precondition(models == nullScores.catalog)
                    return full
                }, readModelCache: { nil }, clock: { syncTime })
            invalidCatalog.updateNow()
            try await wait(invalidCatalog)
            let readback = try CodexModelConfiguration.decode(Data(contentsOf: catalogFile))
            precondition(readback.catalog == nullScores.catalog && readback.catalogUpdatedAt == nullScores.catalogUpdatedAt)
            precondition(readback.pricingUpdatedAt == syncTime && readback.aaUpdatedAt == syncTime && readback.aaScores == full.scores)
            precondition(invalidCatalog.error == CodexConfigurationRefresh.RefreshError.invalidCatalog.localizedDescription)
            precondition(invalidCatalog.aaOnlyIssue == nil && readback.refreshIntervalStartedAt == nullScores.refreshIntervalStartedAt)
        }
        var requests = 0
        var failPricing = false
        var failAA = false
        var pricingPage = fixture
        var currentTime = now
        let service = CodexConfigurationService(fileURL: file, initialConfiguration: base,
            fetchPricing: {
                requests += 1
                if failPricing { throw CodexConfigurationRefresh.RefreshError.invalidSource }
                return pricingPage
            },
            listModels: { catalog }, fetchAA: { _ in if failAA { throw CodexConfigurationRefresh.RefreshError.invalidAA }; return fixtureSnapshot }, clock: { currentTime })
        precondition(service.intervalDays == 7 && service.nextUpdate == nil)
        service.start()
        try await wait(service)
        precondition(requests == 1 && service.error == nil)
        let persisted = try CodexModelConfiguration.decode(Data(contentsOf: file))
        precondition(persisted.aaScores == aaScores && persisted.aaUpdatedAt == now)
        precondition(persisted.catalog == catalog && persisted.catalogUpdatedAt == now && persisted.pricingUpdatedAt == now)
        precondition(service.nextUpdate == now.addingTimeInterval(7 * 86400))
        service.checkIfDue()
        precondition(!service.isRefreshing)
        currentTime = now.addingTimeInterval(2 * 86400)
        failPricing = true
        failAA = true
        service.setIntervalDays(1)
        try await wait(service)
        precondition(requests == 2 && service.error != nil)
        precondition(service.configuration?.aaScores == aaScores && service.configuration?.aaUpdatedAt == now)
        precondition(service.configuration?.pricingUpdatedAt == now && service.configuration?.catalogUpdatedAt == currentTime)
        precondition(service.configuration?.rate(for: "gpt-6.1-sol") == persisted.rate(for: "gpt-6.1-sol"))
        service.checkIfDue()
        precondition(!service.isRefreshing, "A due attempt starts the configured interval even on failure")
        failPricing = false
        failAA = false
        pricingPage = missingTokenRateCell
        service.updateNow()
        try await wait(service)
        precondition(requests == 3 && service.error?.contains("Unverified prices") == true)
        let afterInvalidTable = try CodexModelConfiguration.decode(Data(contentsOf: file))
        precondition(afterInvalidTable.pricingUpdatedAt == persisted.pricingUpdatedAt)
        precondition(afterInvalidTable.models == persisted.models)
        precondition(service.nextUpdate == currentTime.addingTimeInterval(86400))
        service.stop()
        let earlyRefreshFile = folder.appendingPathComponent("early-refresh.json")
        var scheduleClock = now.addingTimeInterval(60)
        var scheduledPage = missingTokenRateCell
        var scheduledRequests = 0
        var legacySchedule = persisted
        legacySchedule.refreshIntervalStartedAt = nil
        func scheduledService() -> CodexConfigurationService {
            CodexConfigurationService(fileURL: earlyRefreshFile, initialConfiguration: legacySchedule,
                fetchPricing: { scheduledRequests += 1; return scheduledPage }, listModels: { catalog },
                fetchAA: { _ in fixtureSnapshot }, readModelCache: { nil }, clock: { scheduleClock })
        }
        let earlyRefresh = scheduledService()
        earlyRefresh.updateNow()
        try await wait(earlyRefresh)
        precondition(scheduledRequests == 1 && earlyRefresh.error != nil)
        let afterPartialPricing = try CodexModelConfiguration.decode(Data(contentsOf: earlyRefreshFile))
        precondition(afterPartialPricing.models == persisted.models && afterPartialPricing.pricingUpdatedAt == now)
        precondition(earlyRefresh.nextUpdate == now.addingTimeInterval(7 * 86400))
        earlyRefresh.stop()
        scheduleClock.addTimeInterval(3600)
        let resumed = scheduledService()
        resumed.start()
        precondition(!resumed.isRefreshing && scheduledRequests == 1 && resumed.nextUpdate == earlyRefresh.nextUpdate)
        // Browsing a draft interval previews the due date without saving or calling a model.
        let due = now.addingTimeInterval(14 * 86400)
        precondition(resumed.nextUpdate(afterDays: 14) == due)
        precondition(resumed.nextUpdate(afterDays: 365) == now.addingTimeInterval(365 * 86400))
        precondition(resumed.intervalDays == 7 && resumed.nextUpdate == earlyRefresh.nextUpdate && scheduledRequests == 1)
        resumed.setIntervalDays(14)
        precondition(resumed.nextUpdate == due && scheduledService().intervalDays == 14)
        scheduleClock = due.addingTimeInterval(-1)
        resumed.checkIfDue()
        precondition(!resumed.isRefreshing && scheduledRequests == 1)
        scheduledPage = fixture
        scheduleClock = due
        resumed.checkIfDue()
        try await wait(resumed)
        precondition(scheduledRequests == 2 && resumed.error == nil && resumed.configuration?.pricingUpdatedAt == due)
        scheduleClock.addTimeInterval(60)
        resumed.updateNow()
        try await wait(resumed)
        precondition(scheduledRequests == 3 && resumed.nextUpdate == scheduleClock.addingTimeInterval(14 * 86400))
        resumed.stop()

        let offlineFile = folder.appendingPathComponent("first-run-offline.json")
        var offlineClock = now
        var offlineRequests = 0
        func offlineService() -> CodexConfigurationService {
            CodexConfigurationService(fileURL: offlineFile, initialConfiguration: base,
                fetchPricing: { offlineRequests += 1; throw URLError(.notConnectedToInternet) },
                listModels: { throw URLError(.notConnectedToInternet) }, fetchAA: { _ in throw URLError(.notConnectedToInternet) },
                readModelCache: { nil }, clock: { offlineClock })
        }
        let firstOffline = offlineService()
        firstOffline.start()
        try await wait(firstOffline)
        let offlineCard = try CodexModelConfiguration.decode(Data(contentsOf: offlineFile))
        precondition(offlineCard.refreshIntervalStartedAt == now)
        precondition(offlineCard.pricingUpdatedAt == nil && offlineCard.catalogUpdatedAt == nil && offlineCard.aaUpdatedAt == nil)
        for delay in [60.0, 3600.0] {
            offlineClock = now.addingTimeInterval(delay)
            firstOffline.checkIfDue()
            precondition(!firstOffline.isRefreshing && offlineRequests == 1)
        }
        firstOffline.stop()
        let offlineReload = offlineService()
        offlineReload.start()
        precondition(!offlineReload.isRefreshing && offlineReload.nextUpdate == now.addingTimeInterval(7 * 86400))
        offlineClock = now.addingTimeInterval(7 * 86400)
        offlineReload.checkIfDue()
        try await wait(offlineReload)
        precondition(offlineRequests == 2 && offlineReload.nextUpdate == offlineClock.addingTimeInterval(7 * 86400))
        offlineReload.stop()
        let restored = CodexConfigurationService(fileURL: file, initialConfiguration: base, readModelCache: { nil })
        precondition(restored.intervalDays == 1 && restored.configuration?.catalog == catalog)
        restored.stop()
        // Load an otherwise current configuration with legacy estimate keys.
        var legacyEstimates = persisted.retainingCodexModels()
        legacyEstimates.updateIntervalDays = 14
        var oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacyEstimates)) as! [String: Any]
        oldJSON["subscriptionEstimates"] = ["plus": ["credits": 3456, "basis": "User estimate"]]
        oldJSON["subscriptionMultipliers"] = ["pro": 20]
        oldJSON["fastPolicies"] = [["family": "gpt-6.1-sol", "includedSubscription": 2.5]]
        oldJSON["ultrafastPolicies"] = [["model": "gpt-6.2-sol", "includedSubscription": 6]]
        try JSONSerialization.data(withJSONObject: oldJSON).write(to: file)
        let migrated = CodexConfigurationService(fileURL: file, initialConfiguration: base,
                                                  readModelCache: { nil }, clock: { currentTime })
        migrated.start()
        precondition(!migrated.isRefreshing)
        migrated.stop()
        let migratedData = try Data(contentsOf: file)
        let cleaned = try CodexModelConfiguration.decode(migratedData)
        let cleanedJSON = try JSONSerialization.jsonObject(with: migratedData) as! [String: Any]
        precondition(["subscriptionEstimates", "subscriptionMultipliers", "fastPolicies", "ultrafastPolicies"]
            .allSatisfy { cleanedJSON[$0] == nil })
        precondition(cleaned.updateIntervalDays == 14 && cleaned.models == persisted.models
            && cleaned.catalog == persisted.catalog && cleaned.aaScores == persisted.aaScores)
        precondition(cleaned.refreshIntervalStartedAt == persisted.refreshIntervalStartedAt
            && cleaned.pricingUpdatedAt == persisted.pricingUpdatedAt)

        // An update-interval edit persists even while a network refresh is suspended.
        let editFile = folder.appendingPathComponent("editable.json")
        var fetchContinuation: CheckedContinuation<CodexConfigurationRefresh.PricingPages, Error>?
        let editing = CodexConfigurationService(fileURL: editFile, initialConfiguration: base,
            fetchPricing: { try await withCheckedThrowingContinuation { fetchContinuation = $0 } },
            listModels: { catalog }, fetchAA: { _ in fixtureSnapshot }, clock: { now })
        editing.updateNow()
        for _ in 0..<1000 {
            if fetchContinuation != nil { break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        guard let fetchContinuation else { fatalError("Refresh did not start") }
        let duringFetch = try CodexModelConfiguration.decode(Data(contentsOf: editFile))
        precondition(duringFetch.refreshIntervalStartedAt == now && duringFetch.pricingUpdatedAt == nil)
        editing.setIntervalDays(14)
        fetchContinuation.resume(returning: fixture)
        try await wait(editing)
        precondition(editing.intervalDays == 14)
        let editedRestart = CodexConfigurationService(fileURL: editFile, initialConfiguration: base, readModelCache: { nil })
        precondition(editedRestart.intervalDays == 14 && editedRestart.nextUpdate == now.addingTimeInterval(14 * 86400))
        editing.stop()
        editedRestart.stop()

        try Data("invalid".utf8).write(to: file)
        let corrupt = CodexConfigurationService(fileURL: file, initialConfiguration: base, readModelCache: { nil })
        precondition(corrupt.error != nil && corrupt.configuration?.revision == base.revision)
        // A failed settings write preserves the previous interval and file.
        let blocked = CodexConfigurationService(fileURL: file.appendingPathComponent("child.json"), initialConfiguration: base,
                                                fetchPricing: { fixture }, listModels: { catalog }, fetchAA: { _ in fixtureSnapshot }, clock: { now })
        blocked.setIntervalDays(12)
        precondition(blocked.error != nil && blocked.intervalDays == (base.updateIntervalDays ?? 7))
        blocked.updateNow()
        try await wait(blocked)
        precondition(blocked.error != nil && blocked.configuration?.pricingUpdatedAt == nil)
        blocked.checkIfDue()
        precondition(!blocked.isRefreshing && blocked.nextUpdate == now.addingTimeInterval(7 * 86400))
        let untouched = try String(contentsOf: file, encoding: .utf8)
        precondition(untouched == "invalid")
        try await checkModelRefresh(root: root, folder: folder, base: base, fixture: fixture)
        let checkAllSources = CommandLine.arguments.contains("--live")
        if CommandLine.arguments.contains("--live-catalog") {
            let models = try await CodexConfigurationRefresh.listModels()
            let local = CodexConfigurationService()
            var configuration = local.configuration!
            configuration.catalog = models
            let displayedIDs = Set(configuration.pricingModels.map(\.id))
            guard displayedIDs == Set(configuration.aaModels.map(\.id)),
                  displayedIDs.isSubset(of: Set(models.map(\.id) + googleIDs)) else {
                throw CodexConfigurationRefresh.RefreshError.invalidCatalog
            }
            print("Live selectable catalog: " + models.map(\.id).joined(separator: ", "))
            print("Migrated local catalog: " + (local.configuration?.catalog ?? []).map(\.id).joined(separator: ", "))
            if !checkAllSources, let index = CommandLine.arguments.firstIndex(of: "--output"),
               CommandLine.arguments.indices.contains(index + 1) {
                try JSONEncoder().encode(configuration).write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]), options: .atomic)
            }
        }
        if checkAllSources {
            try await checkLive(folder: folder)
        }
        print("Configuration checks passed")
    }

    private static func checkNewAAEfforts(root: URL, base: CodexModelConfiguration) async throws {
        let page = try String(contentsOf: root.appendingPathComponent("Tests/ConfigurationChecks/aa-astra.html"), encoding: .utf8)
        let model = CodexModelConfiguration.CatalogModel(id: "gpt-6.3-astra", displayName: "GPT-6.3 Astra",
                                                       reasoningEfforts: ["max", "persistent"], serviceTiers: [])
        var configuration = base
        configuration.catalog = [model]
        // AA can publish a new effort before it appears in the local catalog.
        for effort in ["persistent", "future-2"] {
            let sample = page.replacingOccurrences(of: "persistent", with: effort)
            let snapshot = try await CodexArtificialAnalysis.fetchScores([model]) { url in
                precondition(["/models", "/models/gpt-6-3-astra"].contains(url.path))
                return sample
            }
            try snapshot.requireComplete()
            let updated = try snapshot.applying(to: configuration, at: Date())
            precondition(updated.aaScores?.map(\.effort) == ["max", effort])
            let shown = updated.visibleAAEfforts(for: updated.aaModels.filter { $0.id == model.id })
            precondition(shown.contains("max") && !shown.contains("persistent"))
            if effort == "future-2" { precondition(shown.contains(effort)) }
            precondition(updated.aaScores?.map(\.score) == [64.0301395661311, 62.9643205480681])
        }
        let field = #"\"effort\":{\"slug\":\"persistent\",\"level\":70},"#
        precondition(page.contains(field))
        // A label alone is insufficient evidence of a new effort. Preserve valid siblings.
        let legacy = page.replacingOccurrences(of: field, with: "")
        let known = try await CodexArtificialAnalysis.fetchScores([model]) { _ in legacy }
        precondition(known.scores.map(\.effort) == ["max", "persistent"])
        for label in ["Preview", "2026-12"] {
            let sample = legacy.replacingOccurrences(of: "(Persistent)", with: "(\(label))")
            let snapshot = try await CodexArtificialAnalysis.fetchScores([model]) { _ in sample }
            try snapshot.requireComplete()
            precondition(snapshot.scores.map(\.effort) == ["max"], "Unexpected AA column for \(label)")
        }
        // A present but malformed field must not fall back to an otherwise valid name.
        for invalid in [#"\"bad/id\""#, #"\"bad id\""#, #"\"\""#, #"\"max\""#, "null", "42", "true", "[]", "{}"] {
            let sample = page.replacingOccurrences(of: #"\"persistent\""#, with: invalid)
            let snapshot = try await CodexArtificialAnalysis.fetchScores([model]) { _ in sample }
            precondition(snapshot.issues.map(\.model) == [model.id] && snapshot.scores.isEmpty)
        }
        for invalid in ["null", "42", "false", "[]", #"\"persistent\""#,
                        #"{\"level\":true}"#, #"{\"level\":-1}"#, #"{\"level\":1.5}"#] {
            let sample = page.replacingOccurrences(of: field, with: #"\"effort\":"# + invalid + ",")
            let snapshot = try await CodexArtificialAnalysis.fetchScores([model]) { _ in sample }
            precondition(snapshot.issues.map(\.model) == [model.id] && snapshot.scores.isEmpty)
        }
        let conflicting = page + page.replacingOccurrences(of: #"\"level\":70"#, with: #"\"level\":60"#)
        let conflict = try await CodexArtificialAnalysis.fetchScores([model]) { _ in conflicting }
        precondition(conflict.issues.map(\.model) == [model.id] && conflict.scores.isEmpty)
        // Synthetic identifiers exercise the column order after a cache round trip.
        configuration.catalog = [.init(id: model.id, displayName: model.displayName,
            reasoningEfforts: ["high", "medium", "ultra", "persistent", "test-z"], serviceTiers: [])]
        for (metadata, expected) in [
            (#"{\"slug\":\"Test-A\",\"level\":35}"#, ["max", "high", "test-a", "medium", "test-z"]),
            (#"{\"slug\":\"test-a\"}"#, ["max", "high", "medium", "test-a", "test-z"]),
            (#"{\"slug\":\"test-a\",\"level\":80}"#, ["test-a", "max", "high", "medium", "test-z"])
        ] {
            let sample = page.replacingOccurrences(of: field, with: #"\"effort\":"# + metadata + ",")
            let snapshot = try await CodexArtificialAnalysis.fetchScores([model]) { _ in sample }
            try snapshot.requireComplete()
            let updated = try snapshot.applying(to: configuration, at: Date())
            precondition(updated.visibleAAEfforts(for: updated.aaModels.filter { $0.id == model.id }) == expected)
        }
    }

    @MainActor private static func checkLive(folder: URL) async throws {
        let local = CodexConfigurationService(storage: .readOnly)
        let file = folder.appendingPathComponent("live.json")
        let service = CodexConfigurationService(fileURL: file, initialConfiguration: local.configuration)
        func argument(_ name: String) throws -> String? {
            guard let index = CommandLine.arguments.firstIndex(of: name) else { return nil }
            guard CommandLine.arguments.indices.contains(index + 1) else { throw CodexRefreshInference.Failure.invalid }
            return CommandLine.arguments[index + 1]
        }
        let rawProvider = try argument("--refresh-provider")
        let model = try argument("--refresh-model")
        if rawProvider != nil || model != nil {
            guard let provider = IslandQuotaProvider(rawValue: rawProvider ?? "codex") else {
                throw CodexConfigurationRefresh.RefreshError.invalidCatalog
            }
            let options = try await RefreshCLI.models(for: provider)
            print("Available choices for \(provider.label): \(options.count)")
            service.setRefreshModel(model, for: provider, options: options)
            guard service.configuration?.refreshTarget == RefreshTarget(provider: provider, model: model) else {
                throw CodexConfigurationRefresh.RefreshError.invalidCatalog
            }
        }
        service.updateNow()
        for _ in 0..<3600 {
            if !service.isRefreshing { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        defer { service.stop() }
        if let error = service.error { print(error) }
        guard !service.isRefreshing, service.error == nil,
              let live = try? CodexModelConfiguration.decode(Data(contentsOf: file)),
              let models = live.catalog, let scores = live.aaScores else { throw CodexRefreshInference.Failure.invalid }
        print("Live AA index \(live.aaIndexVersion ?? "?"), \(scores.count) entries, \(scores.compactMap(\.score).count) numeric")
        for model in models + CodexModelConfiguration.antigravityModels {
            let entries = scores.filter { $0.model == model.id }
            print(model.id + ": " + entries.map { $0.effort + "=" + ($0.score.map { String(format: "%.1f", $0) } ?? "nil") }.joined(separator: ", "))
        }
        guard live.fastModels.allSatisfy({ models.contains($0) && $0.supportsFast }) else {
            throw CodexConfigurationRefresh.RefreshError.invalidCatalog
        }
        if let outputIndex = CommandLine.arguments.firstIndex(of: "--output"), CommandLine.arguments.indices.contains(outputIndex + 1) {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(live).write(to: URL(fileURLWithPath: CommandLine.arguments[outputIndex + 1]), options: .atomic)
        }
        print("Live model refresh: \(live.models.count) rates; \(models.count) Codex models; selector \(live.refreshTarget.provider.label) / \(live.refreshModel ?? "default")")
    }
    @MainActor static func wait(_ service: CodexConfigurationService) async throws {
        for _ in 0..<1000 {
            if !service.isRefreshing { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        fatalError("Update timeout")
    }
}
