import Foundation

extension ConfigurationChecks {
    static func checkHeliumDefaults(_ base: CodexModelConfiguration) {
        let id = "gemini-helium"
        let entries = base.aaScores?.filter { $0.model == id }
        precondition(base.aaIndexVersion == "v5.1")
        precondition(entries?.map(\.effort) == ["minimal", "low", "medium", "high", "xhigh"])
        precondition(entries?.compactMap(\.effortLevel) == [10, 20, 30, 40, 50])
        precondition(entries?.compactMap(\.score) == [20.878648602724, 25.1091515509855, 39.9245351842949,
                                                       49.8110294411515, 54.7610961734445])
        precondition(base.rate(for: id) == .init(input: 1.5, cachedInput: 0.075, output: 7.5))
        precondition(base.rate(for: "gemini-4-helium") == nil)
        var old = base
        old.models.removeAll { $0.id == id }
        old.aaScores = []
        old.updateIntervalDays = 13
        let migrated = old.addingMissingBundledModels()
        precondition(migrated.aaScores == entries && migrated.rate(for: id) == base.rate(for: id))
        precondition(migrated.updateIntervalDays == 13 && migrated.pricingUpdatedAt == old.pricingUpdatedAt)
        precondition(migrated.addingMissingBundledModels().aaScores == entries)
        old.aaIndexVersion = "v5.0.2"
        let incompatible = old.addingMissingBundledModels()
        precondition(incompatible.aaScores == [] && incompatible.rate(for: id) != nil)
        old.aaIndexVersion = base.aaIndexVersion
        old.aaScores = [.init(model: id, effort: "high", score: nil, version: "v5.1",
                              source: "https://artificialanalysis.ai/models/gemini-helium")]
        precondition(old.addingMissingBundledModels().aaScores == old.aaScores)
        var refreshed = migrated
        refreshed.aaScores = []
        precondition(refreshed.addingMissingBundledModels().aaScores == [])
    }

    @MainActor static func checkModelRefresh(root: URL, folder: URL, base: CodexModelConfiguration,
                                            fixture: CodexConfigurationRefresh.PricingPages) async throws {
        let html = try String(contentsOf: root.appendingPathComponent("Tests/ConfigurationChecks/aa-astra.html"), encoding: .utf8)
        let astra = CodexModelConfiguration.CatalogModel(id: "gpt-6.3-astra", displayName: "Astra",
                                                        reasoningEfforts: ["max", "persistent"], serviceTiers: [])
        var config = base
        config.catalog = [astra]
        config.updateIntervalDays = 11
        config.refreshIntervalStartedAt = nil
        config.aaUpdatedAt = nil
        let price = fixture.openAI.replacingOccurrences(of: "gpt-6.2-astra", with: astra.id)
        let reply = """
        {"prices":[{"id":"gpt-6.3-astra","input":1,"cachedInput":3,"output":2},
          {"id":"gemini-4-neon","input":1,"cachedInput":3,"output":2},
          {"id":"gemini-4-carbon","input":1,"cachedInput":3,"output":2},
          {"id":"gemini-helium","input":1,"cachedInput":3,"output":2},
          {"id":"gemini-4-hydrogen","input":1,"cachedInput":3,"output":2}],
         "ratings":[{"row":0,"effort":"persistent"},{"row":1,"effort":"max"}]}
        """
        var clock = Date()
        var selectors: [RefreshTarget] = []
        var output = reply
        // A linked index before the table must not displace the matching model heading.
        var google = "[Neon](#gemini-4-neon)\n" + fixture.gemini
        let duplicate = fixture.gemini + "\n" + fixture.gemini
        precondition(CodexModelRefresh.priceExcerpt(duplicate, id: "gemini-4-neon", google: true) == nil)
        let file = folder.appendingPathComponent("model-refresh.json")
        func makeService() -> CodexConfigurationService {
            CodexConfigurationService(fileURL: file, initialConfiguration: config, refresh: { input in
                try await CodexModelRefresh.refresh(input, load: { url in
                    switch url.host {
                    case "developers.openai.com": return price
                    case "aistudio.google.com": return google
                    case "artificialanalysis.ai": return html
                    default: fatalError("Unexpected network source")
                    }
                }, infer: { prompt, model in
                    precondition(prompt.contains("GPT-6.3 Astra (Persistent)") && prompt.contains("$8.00"))
                    precondition(!prompt.contains("Batch pricing") && !prompt.contains(file.path))
                    selectors.append(model)
                    return Data(output.utf8)
                })
            }, listModels: { [astra] }, readModelCache: { nil }, clock: { clock })
        }

        let scheduled = makeService()
        scheduled.checkIfDue()
        scheduled.updateNow()
        try await wait(scheduled)
        precondition(scheduled.error == nil && selectors == [.init()])
        precondition(scheduled.configuration?.aaScores?.count == 2)
        let schedule = scheduled.nextUpdate
        precondition(schedule == clock.addingTimeInterval(11 * 86400))
        scheduled.setRefreshModel("not-in-catalog")
        precondition(scheduled.configuration?.refreshModel == nil)
        scheduled.setRefreshModel(astra.id)
        scheduled.stop()
        let manual = makeService()
        precondition(manual.nextUpdate == schedule && manual.configuration?.refreshModel == astra.id)
        clock.addTimeInterval(60)
        manual.updateNow()
        try await wait(manual)
        precondition(selectors == [.init(), .init(model: astra.id)] && manual.error == nil)
        let valid = try CodexModelConfiguration.decode(Data(contentsOf: file))
        let next = manual.nextUpdate
        precondition(valid.rate(for: astra.id)?.input == 8 && valid.aaScores?.first?.effort == "max")
        precondition(valid.visibleAAEfforts(for: valid.aaModels) == ["max", "xhigh", "high", "medium", "low", "minimal"])
        precondition(valid.aaScores?.last?.effort == "persistent" && valid.aaScores?.last?.score != nil)
        clock.addTimeInterval(60)
        for bad in ["not JSON", #"{"prices":[],"ratings":[]}"#,
                    reply.replacingOccurrences(of: #""input":1"#, with: #""input":800"#)
                        .replacingOccurrences(of: #""row":1"#, with: #""row":0"#)] {
            output = bad
            manual.updateNow()
            try await wait(manual)
            let retained = try CodexModelConfiguration.decode(Data(contentsOf: file))
            precondition(manual.error != nil && manual.nextUpdate == next)
            precondition(retained.pricingUpdatedAt == valid.pricingUpdatedAt && retained.rate(for: astra.id)?.input == 8)
            precondition(retained.aaScores == valid.aaScores && retained.aaUpdatedAt == valid.aaUpdatedAt)
        }
        manual.setRefreshModel(nil)
        output = reply
        google = "unavailable"
        clock = next!
        manual.checkIfDue()
        try await wait(manual)
        precondition(manual.error != nil && manual.configuration?.aaUpdatedAt == clock)
        precondition(manual.configuration?.pricingUpdatedAt == valid.pricingUpdatedAt)
        precondition(manual.nextUpdate == clock.addingTimeInterval(11 * 86400))
        precondition(selectors.count == 6 && selectors[5] == .init() && makeService().configuration?.refreshModel == nil)
        manual.stop()
        // A changed layout can be interpreted by the model even when the old table parser fails.
        let changedPrice = """
        USD per million tokens
        Standard
        Model | Text output | Cache hits | Text input
        gpt-6.3-astra | $40 | $0.40 | $8
        """
        let changedAA = html.replacingOccurrences(of: "GPT-6.3 Astra (Persistent)", with: "GPT-6.3 Astra · Persistent")
            .replacingOccurrences(of: #"\"effort\":{\"slug\":\"persistent\",\"level\":70},"#, with: "")
        let remapped = reply.replacingOccurrences(of: #""input":1,"cachedInput":3,"output":2"#,
                                                  with: #""input":3,"cachedInput":2,"output":1"#)
        let result = try await CodexModelRefresh.refresh(config, load: { url in
            switch url.host {
            case "developers.openai.com": return changedPrice
            case "aistudio.google.com": throw URLError(.timedOut)
            default: return changedAA
            }
        }, infer: { prompt, _ in
            precondition(prompt.contains("[#1]$40") && prompt.contains("Astra · Persistent"))
            return Data(remapped.utf8)
        })
        let scores = try result.aa?.get()
        precondition(result.rates[astra.id] == .init(input: 8, cachedInput: 0.4, output: 40))
        precondition(result.priceErrors == ["Google"] && scores?.scores.count == 2)
        precondition(scores?.scores.last?.effort == "persistent" && scores?.scores.last?.score == 62.9643205480681)

        // An uncertain row must not silently drop a sibling score or move the next automatic refresh.
        let unresolved = try await CodexModelRefresh.refresh(config, load: { url in
            switch url.host {
            case "developers.openai.com": return price
            case "aistudio.google.com": return fixture.gemini
            default: return changedAA
            }
        }, infer: { prompt, _ in
            precondition(prompt.contains(CodexArtificialAnalysis.nonEffortLabel))
            return Data(reply.replacingOccurrences(of: #""effort":"persistent""#, with: #""effort":"""#).utf8)
        })
        let incomplete = try unresolved.aa?.get()
        precondition(unresolved.priceErrors.isEmpty && incomplete?.issues.map(\.model) == [astra.id])
        precondition(incomplete?.scores.isEmpty == true)
        let early = CodexConfigurationService(storage: .inMemory, initialConfiguration: valid,
            refresh: { _ in unresolved }, listModels: { [astra] }, readModelCache: { nil },
            clock: { next!.addingTimeInterval(-60) })
        early.updateNow()
        try await wait(early)
        precondition(early.aaOnlyIssue == .retained && early.nextUpdate == next)
        precondition(early.configuration?.aaScores == valid.aaScores && early.configuration?.aaUpdatedAt == valid.aaUpdatedAt)
        let evidence = try await CodexArtificialAnalysis.collect([astra]) { _ in changedAA }
        let skipped = CodexArtificialAnalysis.resolve(evidence,
            choices: [0: CodexArtificialAnalysis.nonEffortLabel, 1: "max"], catalog: [astra])
        precondition(skipped.issues.map(\.model) == [astra.id])

        let noneModel = CodexModelConfiguration.CatalogModel(id: astra.id, displayName: astra.displayName,
                                                            reasoningEfforts: ["none", "max"], serviceTiers: [])
        let nonePage = changedAA.replacingOccurrences(of: "Astra · Persistent", with: "Astra · Non-reasoning")
        let noneRows = try await CodexArtificialAnalysis.collect([noneModel]) { _ in nonePage }
        for choice in ["none", "non-reasoning"] {
            let mapped = CodexArtificialAnalysis.resolve(noneRows, choices: [0: choice, 1: "max"], catalog: [noneModel])
            precondition(mapped.issues.isEmpty && mapped.scores.map(\.effort) == ["none", "max"])
            precondition(mapped.scores.first?.score == noneRows.rows.first?.score)
        }
        let unlisted = CodexArtificialAnalysis.resolve(noneRows, choices: [0: "none", 1: "max"], catalog: [astra])
        precondition(unlisted.scores.isEmpty && unlisted.issues.map(\.model) == [astra.id])

        let args = CodexRefreshInference.arguments(model: astra.id)
        precondition(args.contains("--ephemeral") && args.contains("read-only") && args.contains("--output-schema"))
        precondition(args.suffix(3) == ["--model", astra.id, "-"])
        precondition(!CodexRefreshInference.arguments(model: nil).contains("--model"))

        // A legacy fixed Codex model has no provider field.
        var legacy = config
        legacy.refreshModel = astra.id
        let restored = try CodexModelConfiguration.decode(JSONEncoder().encode(legacy))
        precondition(restored.refreshTarget == RefreshTarget(model: astra.id))

        let agyModels = try RefreshCLI.parseModels(Data("""
        Fetching available models...
        gemini-test-high\tGemini Test (High)
        gemini-test-high\tDuplicate
        --invalid\tInvalid
        """.utf8), for: .antigravity)
        let kimiModels = try RefreshCLI.parseModels(Data("""
        {"providers":{"example":{"note":"do-not-save"}},"models":{"example/Test-v1":{"displayName":"Test"},
        "-other":{},"bad\\nname":{}}}
        """.utf8), for: .kimi)
        precondition(agyModels == [.init(id: "gemini-test-high", displayName: "Gemini Test (High)")])
        precondition(kimiModels == [.init(id: "example/Test-v1", displayName: "Test")])
        precondition(!RefreshTarget(model: "example/Test-v1").isValid)
        precondition(!RefreshTarget(provider: .kimi, model: "alias\n").isValid)

        output = reply
        google = fixture.gemini
        for (provider, options) in [(IslandQuotaProvider.antigravity, agyModels), (.kimi, kimiModels)] {
            for id in [nil, options.first?.id] {
                let target = RefreshTarget(provider: provider, model: id)
                let service = makeService()
                let due = service.nextUpdate!
                service.setRefreshModel("invalid-choice", for: provider, options: options)
                precondition(service.refreshTarget != RefreshTarget(provider: provider, model: "invalid-choice"))
                service.setRefreshModel(id, for: provider, options: options)
                let reloaded = makeService()
                precondition(reloaded.refreshTarget == target && reloaded.nextUpdate == due)
                precondition(reloaded.configuration?.refreshModelName == (id == nil ? nil : options[0].displayName))
                let previousCount = selectors.count
                clock = due
                reloaded.checkIfDue()
                reloaded.setRefreshModel(nil)
                reloaded.updateNow()
                try await wait(reloaded)
                precondition(reloaded.error == nil && reloaded.nextUpdate == due.addingTimeInterval(11 * 86400))
                precondition(reloaded.configuration?.catalog == [astra] && reloaded.refreshTarget == target)
                reloaded.updateNow()
                try await wait(reloaded)
                precondition(reloaded.error == nil && selectors.dropFirst(previousCount).elementsEqual([target, target]))
                let saved = try String(contentsOf: file, encoding: .utf8)
                precondition(!saved.contains("do-not-save"))
            }
        }
        // No Codex CLI or cached catalog: a different provider still refreshes bundled Gemini data.
        var fresh = config
        fresh.catalog = nil
        fresh.refreshProvider = .kimi
        fresh.refreshModel = nil
        var attempts: [RefreshTarget] = []
        let geminiPage = html.replacingOccurrences(of: "gpt-6-3-astra", with: "gemini-4-neon")
            .replacingOccurrences(of: "GPT-6.3 Astra", with: "Gemini 4 Neon")
            .replacingOccurrences(of: "openai", with: "google")
            .replacingOccurrences(of: "Persistent", with: "XHigh").replacingOccurrences(of: "persistent", with: "xhigh")
            .replacingOccurrences(of: "Max", with: "High").replacingOccurrences(of: "max", with: "high")
        let geminiReply = reply.replacingOccurrences(of: "persistent", with: "xhigh").replacingOccurrences(of: "max", with: "high")
        let standalone = CodexConfigurationService(storage: .inMemory, initialConfiguration: fresh, refresh: { input in
            try await CodexModelRefresh.refresh(input, load: { url in
                precondition(url.host != "developers.openai.com")
                return url.host == "aistudio.google.com" ? google : geminiPage
            }, infer: { _, target in
                attempts.append(target)
                return Data(geminiReply.utf8)
            })
        }, listModels: { throw CodexAppServerError.executableNotFound })
        standalone.updateNow()
        try await wait(standalone)
        precondition(standalone.catalogUnavailable && standalone.configuration?.pricingUpdatedAt != nil)
        precondition(standalone.error == nil && standalone.configuration?.aaScores?.count == 2)
        precondition(attempts == [.init(provider: .kimi)] && standalone.configuration?.catalog == nil)

        let ready = makeService().configuration!
        let unavailable = CodexConfigurationService(storage: .inMemory, initialConfiguration: ready, refresh: { input in
            attempts.append(input.refreshTarget)
            throw CodexRefreshInference.Failure.unavailable(input.refreshTarget.provider)
        }, listModels: { [astra] })
        unavailable.updateNow()
        try await wait(unavailable)
        precondition(unavailable.error?.contains("Kimi Code") == true && attempts.count == 2)
        precondition(unavailable.refreshTarget == ready.refreshTarget && attempts.last == ready.refreshTarget)
        precondition(unavailable.configuration?.aaScores == ready.aaScores && unavailable.configuration?.models == ready.models)

        let agyArgs = CodexRefreshInference.agyArguments(prompt: "data", model: agyModels[0].id)
        let kimiArgs = CodexRefreshInference.kimiArguments(prompt: "data", model: kimiModels[0].id)
        precondition(agyArgs.suffix(4) == ["--model", agyModels[0].id, "--print", "data"])
        precondition(kimiArgs.dropLast().suffix(3) == ["--model", kimiModels[0].id, "--prompt"])
        precondition(!CodexRefreshInference.agyArguments(prompt: "data", model: nil).contains("--model"))
        precondition(!CodexRefreshInference.kimiArguments(prompt: "data", model: nil).contains("--model"))
        precondition(agyArgs.contains("--disable-slash-commands") && agyArgs.contains("--json-schema"))
        precondition(kimiArgs.contains("--agent-file") && CodexRefreshInference.kimiProfile.contains("tools: []"))
        let agyReply = Data("{\"status\":\"SUCCESS\",\"structured_output\":\(reply)}".utf8)
        let agyAnswer = try CodexRefreshInference.agyAnswer(agyReply)
        let decoded = try JSONDecoder().decode(CodexModelRefresh.Answer.self, from: agyAnswer)
        precondition(decoded.ratings.count == 2 && decoded.prices.count == 5)
        let badStatus = Data(#"{"status":"ERROR","response":"{}"}"#.utf8)
        precondition((try? CodexRefreshInference.agyAnswer(badStatus)) == nil)
        let kimiReply = Data(#"""
        {"role":"user","content":"input"}
        {"role":"assistant","content":"```json\n{\"ratings\":[],\"prices\":[]}\n```"}
        {"type":"session.resume_hint"}
        """#.utf8)
        let kimiAnswer = try CodexRefreshInference.kimiAnswer(kimiReply)
        let kimiDecoded = try JSONDecoder().decode(CodexModelRefresh.Answer.self, from: kimiAnswer)
        precondition(kimiDecoded.prices.isEmpty && kimiDecoded.ratings.isEmpty)
        let blocks = Data(#"""
        {"role":"assistant","content":[{"type":"think","think":"ignore"},{"type":"text","text":"```JSON  \r\n{\"ratings\":[],"},{"type":"text","text":"\"prices\":[]}\r\n```"}]}
        """#.utf8)
        let answer = try CodexRefreshInference.kimiAnswer(blocks)
        let fromBlocks = try JSONDecoder().decode(CodexModelRefresh.Answer.self, from: answer)
        precondition(fromBlocks.prices.isEmpty && fromBlocks.ratings.isEmpty)
        let toolBlock = Data(#"{"role":"assistant","content":[{"type":"tool_use"},{"type":"text","text":"{}"}]}"#.utf8)
        precondition((try? CodexRefreshInference.kimiAnswer(toolBlock)) == nil)
        let toolCall = Data(#"{"role":"assistant","content":"{}","tool_calls":[{}]}"#.utf8)
        precondition((try? CodexRefreshInference.kimiAnswer(toolCall)) == nil)

        // The launcher exits before the child writes the second half of the answer.
        let wrapper = try RefreshCLI(.codex, launch: .init(executableURL: URL(fileURLWithPath: "/bin/sh"), environment: [:]))
        defer { wrapper.cleanUp() }
        let delayed = try await wrapper.execute(["-c", "printf start; (/bin/sleep 0.25; printf end) & exit 0"], timeout: 5)
        precondition(delayed == Data("startend".utf8))
        do {
            _ = try await wrapper.execute(["-c", "(/bin/sleep 10) & exit 0"], timeout: 1)
            preconditionFailure("An inherited pipe must still respect the timeout")
        } catch CodexRefreshInference.Failure.timeout {}
    }
}
