import Darwin
import Foundation
import SQLite3

@main
@MainActor
struct RuntimeChecks {
    private static var failures = 0

    static func main() async {
        if CommandLine.arguments.contains("--shutdown-child-fixture") {
            // Exercise actual process exit; keeping this test process alive
            // would let the old delayed kill hide the orphan regression.
            atexit { CodexAppServerClient.shutdownAll() }
            do {
                let client = CodexAppServerClient()
                try await client.start()
                _ = try await client.request(method: "fixture/pause-for-shutdown")
                if CommandLine.arguments.contains("--stop-first") {
                    client.stop()
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                exit(EXIT_SUCCESS)
            } catch { exit(EXIT_FAILURE) }
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("x-island-runtime-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            setenv("ISLAND_RUNTIME_FIXTURE", directory.path, 1)
            // Local rollout discovery stays inside the disposable fixture too.
            setenv("CODEX_HOME", directory.path, 1)
            defer { try? FileManager.default.removeItem(at: directory) }
            try await checkServerRequestRejection(directory)
            try await checkOutputEOF(directory)
            try await checkStoppedRefresh(directory)
            try await checkStoppedActivity(directory)
            try await checkAccountChange(directory)
            try await checkExpansionRefresh(directory)
            try await checkDisplacedThreads(directory)
            await checkProfileDownloadLimits()
            try await checkApplicationShutdown(directory)
            try await checkLauncherTermination(directory)
            try checkIdentityMigration(directory)
            try checkAgyActivity(directory)
            try checkAgyPluginUpgrade(directory)
            try checkAgyUsage(directory)
            try await checkAgyUsageHistory(directory)
            checkAgyModelDisplay()
            checkKimiModelDisplay()
            checkMixedConversationOrder()
            checkLivePopoverContent()
            checkCombinedActivityTimeline()
            checkTokenConsumptionActivity()
            checkUsageChartStyles()
            checkActivityChartPreference()
            checkCLISelectionLimit()
            checkQuotaVisibilityPreference()
            try await checkKimiSessionActivity(directory)
            try checkKimiQuotaWindows()
            try await checkKimiQuotaEarlyExit(directory)
            checkKimiSubscriptionPlan()
            try checkExecutableSymlinkHandling(directory)
        } catch {
            expect(false, "unexpected error: \(error)")
        }
        guard failures == 0 else {
            fputs("\(failures) runtime check(s) failed\n", stderr)
            exit(EXIT_FAILURE)
        }
        print("All runtime checks passed")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { failures += 1; fputs("FAIL: \(message)\n", stderr) }
    }

    private static func checkAgyModelDisplay() {
        let neon = AgyModelDisplay("gemini-4-neon-medium")
        expect(neon.shortName == "4-Neon" && neon.effort == "medium" && neon.fullName == "gemini-4-neon-medium",
               "shorten the Gemini identifier and preserve it for the model tooltip")
        let flash = AgyModelDisplay("models/gemini-3.5-flash-lite-high")
        expect(flash.shortName == "3.5-Flash-Lite" && flash.effort == "high",
               "keep Gemini version and multi-part model family intact")
        let argon = AgyModelDisplay("Gemini 4 Argon (Low)")
        expect(argon.shortName == "4-Argon" && argon.effort == "low", "handle an AGY display name as well as a slug")
        let preview = AgyModelDisplay("gemini-3.1-pro-preview")
        expect(preview.shortName == "3.1-Pro-Preview" && preview.effort == nil,
               "preserve a Gemini variant suffix that is not a known effort")
        let other = AgyModelDisplay("example-model-medium")
        expect(other.shortName == "example-model-medium" && other.effort == nil,
               "leave other model identifiers intact")
    }

    private static func checkKimiModelDisplay() {
        func label(_ model: String?) -> String? {
            KimiSession(id: "example", title: nil, model: model, updatedAt: .distantPast).shortModelName
        }
        expect(label("kimi-k3.1-pro") == "k3.1-pro", "fit the Kimi version and tier into the dashboard model slot")
        expect(label("kimi-code/k3.1-pro") == "k3.1-pro", "shorten the model identifier reported by Kimi Code")
        expect(label("moonshot/Kimi-k3.1-pro") == "k3.1-pro", "shorten a namespaced Kimi identifier")
        expect(label("custom/example-model") == "custom/example-model", "preserve custom provider aliases")
        expect(label(nil) == nil && label("  ") == nil, "hide an unavailable model")
    }

    private static func checkLivePopoverContent() {
        let usage = ThreadTokenUsage(inputTokens: 100, cachedInputTokens: 40,
            outputTokens: 10, reasoningOutputTokens: 5, totalTokens: 110,
            contextTokensUsed: 110, contextWindowTokens: 1000)
        var thread = ThreadSummary(id: "shared", title: "Task", status: "idle",
            clientSource: .app, model: nil, reasoningEffort: nil, serviceTier: nil,
            serviceTierSource: nil, tokenUsage: usage, executionState: .idle,
            cwd: nil, rolloutPath: nil, updatedAt: nil)
        let context = ThreadContextUsage(used: 495_000, capacity: 512_000)
        func agy(_ counts: AgyTokenCounts) -> DashboardConversation {
            .agy(id: "shared", details: .init(title: nil, model: nil, counts: counts, contextWindow: context), running: nil)
        }
        var kimi = KimiSession(id: "shared", title: nil, model: nil, updatedAt: .distantPast,
                               tokenUsage: .init(inputOther: 7, output: 2, inputCacheRead: 100, inputCacheCreation: 5))
        var rows: [DashboardConversation] = [.codex(thread), agy(.init(calls: 1)), .kimi(kimi)]
        let tokens = rows.enumerated().compactMap { $0.element.tokenPopover(at: $0.offset) }
        let contexts = rows.enumerated().map { $0.element.contextPopover(at: $0.offset) }
        func resolve(_ content: IslandPopoverContent) -> IslandPopoverContent? {
            content.resolved(in: rows, resetCredits: nil)
        }
        expect(tokens.count == 3 && rows.map { $0.sessionTokens?.totalTokens } == [110, 0, 114],
               "preserve each provider's totals, including an AGY call with zero tokens")
        expect(agy(.init()).tokenPopover(at: 1) == nil, "AGY with no calls has no token detail")
        expect(contexts[1] == .context(id: "agy-shared", rank: 1, usage: context, showsLastCall: true),
               "AGY context shows the last call")
        guard tokens.count == 3 else { return }
        thread.tokenUsage?.totalTokens = 500
        thread.tokenUsage?.contextTokensUsed = 300
        kimi.tokenUsage = .init(inputOther: 20, output: 3, inputCacheRead: nil, inputCacheCreation: 6)
        rows = [.codex(thread), agy(.init(calls: 2, input: 20, output: 5, cacheRead: 75)), .kimi(kimi)]
        for i in rows.indices {
            expect(resolve(tokens[i]) == rows[i].tokenPopover(at: i), "refresh stationary token popover for row \(i)")
            expect(resolve(contexts[i]) == rows[i].contextPopover(at: i), "refresh stationary context for row \(i)")
        }
        expect(rows[1].sessionTokens?.totalTokens == 100, "AGY input and cache counts are separate")
        expect(resolve(tokens[2]) != nil && rows[2].sessionTokens?.totalTokens == nil,
               "Kimi keeps partial details when its total is unknown")
        rows.swapAt(1, 2)
        expect(resolve(tokens[1]) == nil && resolve(tokens[2]) == nil && resolve(contexts[1]) == nil,
               "moving between providers with the same raw ID dismisses the old popover")
        rows.swapAt(0, 1)
        expect(resolve(tokens[0]) == nil && resolve(contexts[0]) == nil, "moving a Codex row dismisses its popovers")
        let moved = rows[1].tokenPopover(at: 1)
        expect(moved?.identity != tokens[0].identity, "an old row's exit cannot close the new popover")
        expect(moved != nil && moved?.resolved(in: rows, resetCredits: nil) == moved,
               "a Codex tooltip can follow a row below a Kimi session")
        thread.tokenUsage = nil
        kimi.tokenUsage = nil
        rows = [.codex(thread), agy(.init()), .kimi(kimi)]
        expect(tokens.allSatisfy { resolve($0) == nil }, "lost usage dismisses token details for every provider")
        expect(resolve(contexts[0]) == .context(id: "codex-shared", rank: 0, usage: nil, showsLastCall: false),
               "context tooltips can return to the unavailable state")
        rows = []
        expect((tokens + contexts).allSatisfy { resolve($0) == nil }, "removed sessions dismiss tooltips")

        let reset = IslandPopoverContent.reset(.init(availableCount: 3, earliestExpiration: nil))
        let newReset = ResetCreditSummary(availableCount: 1, earliestExpiration: Date(timeIntervalSince1970: 2_000_000_000))
        expect(reset.resolved(in: [], resetCredits: newReset) == .reset(newReset), "refresh reset tooltip")
        expect(reset.resolved(in: [], resetCredits: .empty) == nil && resolve(reset) == nil,
               "exhausted or unavailable reset credits dismiss the tooltip")
    }

    private static func checkMixedConversationOrder() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func thread(_ id: String, age: TimeInterval, state: ThreadExecutionState) -> ThreadSummary {
            ThreadSummary(id: id, title: id, status: "", clientSource: .tui, model: nil,
                          reasoningEffort: nil, serviceTier: nil, serviceTierSource: nil, tokenUsage: nil,
                          executionState: state, cwd: nil, rolloutPath: nil, updatedAt: now.addingTimeInterval(-age))
        }
        let codex = [thread("older", age: 300, state: .idle),
                     thread("new", age: 5, state: .running),
                     thread("older-2", age: 500, state: .idle)]
        let agy = ["finished": AgySessionDetails(title: "Finished", model: nil, counts: AgyTokenCounts(),
                                                 updatedAt: now.addingTimeInterval(-30))]
        let running = AgyActivity.Session(id: "working", conversationID: nil, model: nil,
                                          updatedAt: now.addingTimeInterval(-20))
        let kimi = KimiSession(id: "working", title: "Kimi test", model: nil, updatedAt: now.addingTimeInterval(-10))
        let ordered = DashboardConversation.ordered(codex: codex, agy: agy, runningAgy: [running], kimi: [kimi])
        expect(ordered.map(\.id) == ["codex-new", "kimi-working", "agy-working", "agy-finished", "codex-older", "codex-older-2"],
               "rank active sessions and completed sessions by recency across the three providers")
        let navigation = IslandNavigation(defaults: nil)
        for provider in IslandQuotaProvider.allCases {
            navigation.setQuotaVisibility(false, for: provider)
            navigation.setCompactQuotaVisibility(false, for: provider)
        }
        let quotasHidden = DashboardConversation.ordered(
            codex: codex, agy: agy, runningAgy: [running], kimi: [kimi],
            enabledProviders: Set(navigation.enabledProviders)
        )
        expect(quotasHidden.map(\.id) == ordered.map(\.id), "quota placement switches do not hide sessions")
        for provider in IslandQuotaProvider.allCases {
            navigation.setProviderEnabled(false, for: provider)
            let visible = DashboardConversation.ordered(
                codex: codex, agy: agy, runningAgy: [running], kimi: [kimi],
                enabledProviders: Set(navigation.enabledProviders)
            )
            let prefix = provider == .antigravity ? "agy" : provider.rawValue
            expect(visible.map(\.id) == ordered.map(\.id).filter { !$0.hasPrefix("\(prefix)-") },
                   "the CLI switch hides only the matching provider's sessions")
            navigation.setProviderEnabled(true, for: provider)
        }
        let finishedOnly = DashboardConversation.ordered(codex: codex, agy: agy, runningAgy: [])
        expect(finishedOnly.prefix(3).map(\.id) == ["codex-new", "agy-finished", "codex-older"],
               "starting Codex work leaves the latest completed AGY session in the mixed list")
        var finishedKimi = kimi
        finishedKimi.state = .idle
        let mixedFinished = DashboardConversation.ordered(codex: codex, agy: agy, runningAgy: [running], kimi: [finishedKimi])
        expect(mixedFinished.map(\.id).prefix(3) == ["codex-new", "agy-working", "kimi-working"],
               "a completed Kimi session is retained among recent rows below active work")
    }

    private static func checkAgyActivity(_ directory: URL) throws {
        let activity = directory.appendingPathComponent("activity", isDirectory: true)
        try FileManager.default.createDirectory(at: activity, withIntermediateDirectories: true)

        var process = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &process, size) == size else {
            expect(false, "read test process identity")
            return
        }
        let staleStamp = "\(process.pbi_pid).\(process.pbi_start_tvsec + 1).\(process.pbi_start_tvusec)"
        let stale = activity.appendingPathComponent("\(staleStamp).\(String(repeating: "c", count: 64)).active")
        let first = UUID()
        let second = UUID()

        func record(_ event: String, conversation: UUID, reason: String? = nil, fullyIdle: Bool? = nil) throws -> Bool {
            var payload: [String: Any] = ["hookEventName": event, "conversationId": conversation.uuidString]
            payload["terminationReason"] = reason
            payload["fullyIdle"] = fullyIdle
            let data = try JSONSerialization.data(withJSONObject: payload)
            return AgyActivity.recordHook(data, process: process, in: activity)
        }

        try Data().write(to: stale)
        expect(!AgyActivity.isRunning(in: activity), "an activity marker from a reused PID does not start the pulse")
        expect(!FileManager.default.fileExists(atPath: stale.path), "stale activity markers are removed")

        let firstStarted = try record("PreInvocation", conversation: first)
        let secondStarted = try record("PreInvocation", conversation: second)
        expect(!firstStarted && !secondStarted, "starting a turn does not send a completion")
        expect(AgyActivity.isRunning(in: activity), "AGY activity starts the pulse")

        let pending = try record("Stop", conversation: first, reason: "NO_TOOL_CALL", fullyIdle: false)
        expect(!pending && AgyActivity.activeSessions(in: activity).count == 2,
               "a turn with background work stays active and silent")
        let completed = try record("Stop", conversation: first, reason: "NO_TOOL_CALL", fullyIdle: true)
        expect(completed, "a fully idle, successful turn sends a completion")
        expect(AgyActivity.isRunning(in: activity), "one completed turn leaves a second active turn running")
        let repeated = try record("Stop", conversation: first, reason: "NO_TOOL_CALL", fullyIdle: true)
        expect(!repeated, "repeating a Stop for the same turn does not send another completion")

        let canceled = try record("Stop", conversation: second, reason: "USER_CANCELED", fullyIdle: true)
        expect(!canceled && !AgyActivity.isRunning(in: activity), "canceling clears activity and stays silent")
        _ = try record("PreInvocation", conversation: first)
        let failed = try record("Stop", conversation: first, reason: "ERROR", fullyIdle: true)
        expect(!failed && !AgyActivity.isRunning(in: activity), "an error clears activity and stays silent")
        _ = try record("PreInvocation", conversation: first)
        let next = try record("Stop", conversation: first, reason: "NO_TOOL_CALL", fullyIdle: true)
        expect(next && !AgyActivity.isRunning(in: activity), "a new turn in the same conversation can send a completion")
    }

    private static func checkIdentityMigration(_ directory: URL) throws {
        let manager = FileManager.default
        let support = directory.appendingPathComponent("Application Support")
        let previousDirectory = support.appendingPathComponent(PreviousIslandIdentity.storageName)
        let previous = previousDirectory.appendingPathComponent("CodexConfiguration.json")
        let configuration = Data(#"{"updateIntervalDays":14}"#.utf8)
        try manager.createDirectory(at: previousDirectory, withIntermediateDirectories: true)
        try configuration.write(to: previous)
        let current = IslandDataMigration.configurationURLForLaunch(in: support, allowMigration: true)
        let migratedConfiguration = try Data(contentsOf: current)
        expect(current == IslandDataMigration.configurationURL(in: support) && migratedConfiguration == configuration,
               "the identity change preserves the existing model configuration")
        expect(!manager.fileExists(atPath: previousDirectory.path), "migration removes the empty previous data directory")
        expect(IslandDataMigration.configurationURLForLaunch(in: support, allowMigration: true) == current,
               "configuration migration can be repeated")

        let domain = "com.xisland.migration-fixture.\(UUID().uuidString)"
        let previousDomain = "\(domain).previous"
        let defaults = UserDefaults.standard
        defer {
            defaults.removePersistentDomain(forName: previousDomain)
            defaults.removePersistentDomain(forName: domain)
        }
        let previousPrefix = PreviousIslandIdentity.preferencePrefix
        let currentPrefix = IslandIdentity.preferencePrefix
        defaults.setPersistentDomain([
            "\(previousPrefix)languagePreference": "chinese",
            "\(previousPrefix)completionSoundEnabled": true
        ], forName: previousDomain)
        defaults.setPersistentDomain(["\(currentPrefix)completionSoundEnabled": false], forName: domain)
        IslandDataMigration.migratePreferences(defaults: defaults, previousDomain: previousDomain, currentDomain: domain)
        let migrated = defaults.persistentDomain(forName: domain)
        expect(migrated?["\(currentPrefix)languagePreference"] as? String == "chinese",
               "the preference key is migrated to the new domain")
        expect(migrated?["\(currentPrefix)completionSoundEnabled"] as? Bool == false,
               "migration preserves a preference already set in the new domain")
        expect(defaults.persistentDomain(forName: previousDomain)?.isEmpty ?? true,
               "migration clears the previous preference domain")

        var directRun = migrated ?? [:]
        directRun["\(previousPrefix)displayTarget"] = "builtIn"
        defaults.setPersistentDomain(directRun, forName: domain)
        IslandDataMigration.migratePreferences(defaults: defaults, previousDomain: previousDomain, currentDomain: domain)
        let directRunPreferences = defaults.persistentDomain(forName: domain)
        expect(directRunPreferences?["\(currentPrefix)displayTarget"] as? String == "builtIn"
               && directRunPreferences?["\(previousPrefix)displayTarget"] == nil,
               "running from source also migrates preference keys stored in the current domain")
    }

    private static func checkAgyPluginUpgrade(_ directory: URL) throws {
        let manager = FileManager.default
        let packaged = directory.appendingPathComponent("bundled-activity-plugin")
        try manager.createDirectory(at: packaged, withIntermediateDirectories: true)
        let previousName = "\(PreviousIslandIdentity.slug)-activity"
        let currentName = "x-island-activity"
        let previousDisplayName = PreviousIslandIdentity.displayName
        let previousExecutable = "/Applications/\(previousDisplayName).app/Contents/MacOS/\(previousDisplayName)"
        let legacyManifest = [
            "name": previousName,
            "displayName": "\(previousDisplayName) Activity",
            "description": "Shows local Antigravity CLI activity in \(previousDisplayName).",
            "version": "1.0.0"
        ]
        let newManifest = [
            "name": currentName,
            "displayName": "x-island Activity",
            "description": "Shows local Antigravity CLI activity in x-island.",
            "version": "1.0.0"
        ]
        try JSONEncoder().encode(newManifest).write(to: packaged.appendingPathComponent("plugin.json"))
        for customized in [false, true] {
            let home = directory.appendingPathComponent(customized ? "custom-plugin" : "standard-plugin")
            let plugins = home.appendingPathComponent(".gemini/config/plugins")
            let previous = plugins.appendingPathComponent(previousName)
            let current = plugins.appendingPathComponent(currentName)
            try manager.createDirectory(at: previous, withIntermediateDirectories: true)
            var installedManifest = legacyManifest
            let suffix = customized ? " # local customization" : ""
            if customized {
                installedManifest["displayName"] = "My activity monitor"
                installedManifest["additionalSetting"] = "custom value"
            }
            let command = "exec '\(previousExecutable)' --agy-activity-hook\(suffix)"
            let hooks = [previousName: ["PreInvocation": [["command": command, "timeout": 2]]]]
            try JSONEncoder().encode(installedManifest).write(to: previous.appendingPathComponent("plugin.json"))
            try JSONSerialization.data(withJSONObject: hooks).write(to: previous.appendingPathComponent("hooks.json"))
            try Data("local file".utf8).write(to: previous.appendingPathComponent("fixture.txt"))

            AgyActivity.upgradeInstalledPlugin(from: packaged, home: home)
            AgyActivity.upgradeInstalledPlugin(from: packaged, home: home)
            expect(!manager.fileExists(atPath: previous.path), "the plugin is registered under the new directory name")
            let manifest = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: current.appendingPathComponent("plugin.json")))
            var expectedManifest = newManifest
            if customized {
                expectedManifest["displayName"] = installedManifest["displayName"]
                expectedManifest["additionalSetting"] = installedManifest["additionalSetting"]
            }
            expect(manifest == expectedManifest, "plugin rebranding preserves customized manifest fields")
            let installedHooks = try JSONSerialization.jsonObject(with: Data(contentsOf: current.appendingPathComponent("hooks.json")))
                as? [String: [String: [[String: Any]]]]
            let handler = installedHooks?[currentName]?["PreInvocation"]?.first
            let expectedCommand = "exec '\(AgyActivity.installedExecutablePath)' --agy-activity-hook\(suffix)"
            expect(handler?["command"] as? String == expectedCommand && handler?["timeout"] as? Int == 2
                   && installedHooks?[previousName] == nil,
                   "the renamed hook uses the current executable and retains custom arguments")
            expect(manager.fileExists(atPath: current.appendingPathComponent("fixture.txt").path),
                   "plugin migration retains user files")
        }
    }

    private static func checkCombinedActivityTimeline() {
        let agyCounts = AgyTokenCounts(input: 6, output: 3, cacheRead: 1)
        let daily = DashboardUsageBucket.daily(codex: [
            .init(startDate: "2026-11-01", tokens: 20),
            .init(startDate: "2026-11-02", tokens: 4)
        ], agy: [
            .init(start: "2026-11-02", counts: agyCounts),
            .init(start: "2026-10-31", counts: agyCounts)
        ], kimi: [.init(startDate: "2026-11-02", tokens: 11)])
        expect(daily.map(\.id) == [.day("2026-11-01"), .day("2026-11-02")], "the daily plot keeps the displayed calendar window")
        expect(daily.first?.agyCounts == nil && daily.last?.agyCounts == agyCounts,
               "daily counts are matched by date even when the sources cover different dates")
        expect(daily.map(\.totalTokens) == [20, 25], "each stacked bar scales by the three combined provider totals")

        let calendar = CodexUsageTimeline.calendar(timeZone: TimeZone(identifier: "America/Los_Angeles")!)
        let now = ISO8601DateFormatter().date(from: "2026-11-01T09:30:00Z")!
        let current = now.addingTimeInterval(-1_800)
        let previous = current.addingTimeInterval(-3_600)
        let hourly = DashboardUsageBucket.hourly(codex: [.init(hourStart: previous, tokens: 20)], agy: [
            .init(start: current, counts: agyCounts),
            .init(start: previous, counts: .init())
        ], kimi: [.init(hourStart: current, tokens: 11)], now: now, calendar: calendar)
        expect(hourly.last?.kimiTokens == 11 && hourly.last?.totalTokens == 21,
               "Kimi counts are aligned to the same hour as the other providers")
        expect(hourly.count == 48 && hourly.last?.id == .hour(current), "the hourly timeline ends at the current hour")
        let lastPair = Array(hourly.suffix(2))
        if lastPair.count == 2 {
            expect(lastPair[0].id == .hour(previous) && lastPair[0].codexTokens == 20 && lastPair[0].agyCounts?.totalTokens == 0,
                   "the first repeated hour keeps its Codex usage and known zero AGY usage")
            expect(lastPair[1].codexTokens == nil && lastPair[1].agyCounts == agyCounts,
                   "the second repeated hour shows AGY without borrowing Codex usage from the previous hour")
        }
    }

    private static func checkUsageChartStyles() {
        expect(UsageChartBarStyle.byProvider([]).isEmpty, "no enabled CLI has no chart style")
        for (index, provider) in IslandQuotaProvider.allCases.enumerated() {
            expect(UsageChartBarStyle.byProvider([provider]) == [provider: .solid],
                   "a single enabled CLI is always solid")
            for second in IslandQuotaProvider.allCases.dropFirst(index + 1) {
                expect(UsageChartBarStyle.byProvider([provider, second]) == [provider: .solid, second: .outlined],
                       "any two enabled CLIs use solid and hollow in display order")
            }
        }
        expect(UsageChartBarStyle.byProvider([.codex, .antigravity, .kimi])
               == [.codex: .solid, .antigravity: .tinted, .kimi: .outlined],
               "three CLIs use solid, lightly filled, and hollow in display order")
    }

    private static func checkTokenConsumptionActivity() {
        let now = ContinuousClock.now
        let today = Date(timeIntervalSince1970: 1_700_000_000)
        let tomorrow = today.addingTimeInterval(86_400)
        func sample(_ tokens: Int64, running: Bool = true) -> TokenConsumptionActivity.Sample {
            .init(dayStart: today, tokens: tokens, isRunning: running)
        }

        for provider in IslandQuotaProvider.allCases {
            var activity = TokenConsumptionActivity()
            activity.update([provider: sample(100, running: false)], now: now)
            activity.update([provider: sample(100)], now: now)
            expect(activity.playback(at: now) == .stopped, "loading totals or starting work alone does not animate")
            activity.update([provider: sample(101)], now: now)
            let finish = now.advanced(by: .seconds(5))
            activity.update([provider: sample(101)], now: finish)
            expect(activity.playback(at: finish) == .running,
                   "a consuming CLI keeps the trail running between usage reports")
            activity.update([provider: sample(101, running: false)], now: finish)
            expect(activity.playback(at: finish) == .stopped, "completion without new usage stops the trail")
            activity.update([provider: sample(102, running: false)], now: finish)
            let deadline = finish.advanced(by: .milliseconds(1600))
            expect(activity.playback(at: finish) == .until(deadline) && activity.playback(at: deadline) == .stopped,
                   "a late usage update lasts exactly 1.6 seconds")
            activity.update([provider: sample(90)], now: deadline)
            activity.update([provider: sample(102)], now: deadline)
            expect(activity.playback(at: deadline) == .stopped, "a counter recovering to its old high does not replay")
            activity.update([provider: sample(103)], now: deadline)
            expect(activity.playback(at: deadline) == .running, "growth beyond the previous high resumes animation")
            activity.update([provider: .init(dayStart: tomorrow, tokens: 150, isRunning: true)], now: deadline)
            expect(activity.playback(at: deadline) == .stopped, "a new day establishes a fresh baseline")
        }

        var activity = TokenConsumptionActivity()
        activity.update([.antigravity: sample(40), .kimi: sample(0)], now: now)
        activity.update([.antigravity: sample(35), .kimi: sample(5)], now: now)
        expect(activity.playback(at: now) == .running, "Kimi growth counts even when combined usage is unchanged")
        activity.update([.antigravity: sample(35), .kimi: sample(5, running: false)], now: now)
        expect(activity.playback(at: now) == .stopped, "another running CLI without growth cannot sustain the trail")
        activity.update([.antigravity: sample(45), .kimi: sample(6, running: false)], now: now)
        expect(activity.playback(at: now) == .running, "AGY keeps the trail running over a late Kimi report")
        let later = now.advanced(by: .seconds(1))
        activity.update([.kimi: sample(6, running: false)], now: later)
        expect(activity.playback(at: later) == .until(now.advanced(by: .milliseconds(1600))),
               "disabling AGY preserves only the remaining Kimi deadline")
        activity.update([:], now: later)
        activity.update([.kimi: sample(200)], now: later)
        expect(activity.playback(at: later) == .stopped, "re-enabling a CLI does not replay usage accrued while disabled")
        activity.update([.kimi: sample(201), .codex: sample(10)], now: later)
        activity.update([.kimi: sample(201), .codex: sample(11)], now: later)
        activity.update([.kimi: sample(201, running: false), .codex: sample(11)], now: later)
        expect(activity.playback(at: later) == .running, "ending Kimi leaves a concurrently consuming Codex active")
    }

    private static func checkActivityChartPreference() {
        let suite = "x-island-chart-fixture-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            expect(false, "create chart preference fixture")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let navigation = IslandNavigation(defaults: defaults)
        expect(!navigation.isActivityChartExpanded, "the chart starts collapsed with fresh preferences")
        navigation.toggleActivityChart()
        navigation.navigate(to: .islandSettings)
        navigation.reset()
        expect(navigation.isActivityChartExpanded, "navigating away and collapsing the island preserves the chart state")
        let reopened = IslandNavigation(defaults: defaults)
        expect(reopened.isActivityChartExpanded, "an expanded chart is restored on restart")
        reopened.toggleActivityChart()
        expect(!IslandNavigation(defaults: defaults).isActivityChartExpanded, "a collapsed chart is also restored")
        let legacyAgyChartKey = "xIsland.agyActivityChartExpanded"
        defaults.set(true, forKey: legacyAgyChartKey)
        let migrated = IslandNavigation(defaults: defaults)
        expect(migrated.isActivityChartExpanded, "opening either legacy chart opens the combined chart after an update")
        expect(defaults.object(forKey: legacyAgyChartKey) == nil, "the legacy AGY chart preference is retired")
        migrated.toggleActivityChart()
        expect(!IslandNavigation(defaults: defaults).isActivityChartExpanded, "closing the combined chart takes precedence after migration")
    }

    private static func checkCLISelectionLimit() {
        let installed: Set<String> = ["codex", "agy", "kimi", "fourth"]
        var selection = IslandCLISelection(preferred: ["codex", "agy", "kimi"], limit: 3)
        expect(!selection.canToggle("fourth", installed: installed)
               && !selection.setEnabled(true, for: "fourth", installed: installed),
               "a fourth installed CLI is locked out even if the caller bypasses the picker")
        expect(selection.canToggle("kimi", installed: installed)
               && selection.setEnabled(false, for: "kimi", installed: installed)
               && selection.canToggle("fourth", installed: installed),
               "the existing selection can be edited and immediately frees a slot")
        expect(!selection.canToggle("missing", installed: installed)
               && !selection.setEnabled(true, for: "missing", installed: installed),
               "a missing CLI is unavailable even with an open slot")
        expect(selection.setEnabled(true, for: "fourth", installed: installed)
               && selection.preferred == ["codex", "agy", "fourth"],
               "a newly selected CLI fills the vacant slot")
        let withoutAgy = installed.subtracting(["agy"])
        expect(selection.canToggle("kimi", installed: withoutAgy)
               && selection.setEnabled(true, for: "kimi", installed: withoutAgy),
               "replacing a missing selected CLI uses its vacant slot")
        expect(selection.preferred == ["codex", "fourth", "kimi"] && !selection.canToggle("agy", installed: installed),
               "reinstalling a displaced CLI does not override the three current selections")
        let saved = IslandCLISelection(preferred: ["fourth", "fourth", "kimi", "codex", "agy"], limit: 3)
        expect(saved.preferred == ["fourth", "kimi", "codex"],
               "loading preferences keeps the first three distinct selections")
    }

    private static func checkQuotaVisibilityPreference() {
        let suite = "x-island-quota-fixture-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            expect(false, "create quota preference fixture")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        let navigation = IslandNavigation(defaults: defaults)
        expect(navigation.quotaProviders == [.codex, .antigravity, .kimi], "quota starts visible for all three providers")
        expect(navigation.compactQuotaProviders == navigation.quotaProviders, "the initial compact selection shows all three providers")
        navigation.setCompactQuotaVisibility(false, for: .antigravity)
        let reopened = IslandNavigation(defaults: defaults)
        expect(reopened.quotaProviders == [.codex, .antigravity, .kimi], "changing compact rings leaves expanded quotas visible")
        expect(reopened.compactQuotaProviders == [.codex, .kimi], "a compact-only change persists across restart")
        navigation.setQuotaVisibility(false, for: .kimi)
        expect(navigation.compactQuotaProviders == [.codex, .kimi], "the expanded switch leaves the compact selection alone")
        expect(navigation.needsQuota(.kimi), "a compact-only provider still refreshes quota")
        navigation.setProviderEnabled(false, for: .kimi)
        expect(!navigation.needsQuota(.kimi) && !IslandNavigation(defaults: defaults).isProviderEnabled(.kimi),
               "turning off support hides both placements and persists across restart")
        navigation.setProviderEnabled(true, for: .kimi)
        expect(!navigation.showsQuota(.kimi) && navigation.compactQuotaProviders.contains(.kimi),
               "re-enabling support restores the independent switch settings")
        navigation.updateInstalledQuotaProviders([.codex, .antigravity])
        navigation.setProviderEnabled(false, for: .kimi)
        navigation.setCompactQuotaVisibility(false, for: .kimi)
        expect(!navigation.needsQuota(.kimi) && navigation.prefersProviderEnabled(.kimi),
               "missing CLIs are unavailable without changing their saved preferences")
        navigation.setCompactQuotaVisibility(true, for: .antigravity)
        navigation.updateInstalledQuotaProviders(Set(IslandQuotaProvider.allCases))
        expect(navigation.compactQuotaProviders.contains(.kimi), "a CLI becomes available again with its saved preferences")
        navigation.setCompactQuotaVisibility(false, for: .antigravity)
        navigation.setCompactQuotaVisibility(false, for: .codex)
        navigation.setCompactQuotaVisibility(false, for: .kimi)
        expect(IslandNavigation(defaults: defaults).compactQuotaProviders.isEmpty, "an explicit empty compact selection persists")
        navigation.setCompactQuotaVisibility(true, for: .kimi)
        expect(navigation.compactQuotaProviders == [.kimi], "a compact ring can be re-enabled independently")
        for provider in IslandQuotaProvider.allCases {
            navigation.setQuotaVisibility(false, for: provider)
        }
        expect(IslandNavigation(defaults: defaults).quotaProviders.isEmpty, "hiding all quota providers persists")
        navigation.setQuotaVisibility(true, for: .kimi)
        navigation.navigate(to: .dashboard)
        expect(IslandNavigation(defaults: defaults).quotaProviders == [.kimi], "one provider can be re-enabled independently")
        for provider in IslandQuotaProvider.allCases {
            navigation.setProviderEnabled(false, for: provider)
        }
        expect(IslandNavigation(defaults: defaults).enabledProviders.isEmpty,
               "reopening with an explicitly empty CLI selection does not enable any default provider")
    }

    private static func checkKimiSessionActivity(_ directory: URL) async throws {
        let root = directory.appendingPathComponent("kimi-fixture")
        let locks = root.appendingPathComponent("locks/sessions")
        let session = root.appendingPathComponent("sessions/wd_workspace/session-example")
        let agent = session.appendingPathComponent("agents/main")
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: locks, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: agent, withIntermediateDirectories: true)
        let log = agent.appendingPathComponent("wire.jsonl")
        let lock = locks.appendingPathComponent("session-example.lock")
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        var systemInfo = utsname()
        guard uname(&systemInfo) == 0 else {
            expect(false, "read the local hostname for the Kimi lock fixture")
            return
        }
        let hostname = withUnsafeBytes(of: systemInfo.nodename) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        func writeLock(startedAt: Int64, holderHostname: String) throws {
            let data = try JSONSerialization.data(withJSONObject: [
                "pid": getpid(), "hostname": holderHostname, "startedAt": startedAt
            ])
            try data.write(to: lock, options: .atomic)
        }
        let reader = KimiSessionActivity(dataDirectory: root)
        try Data(#"{"title":" Fixture  session "}"#.utf8).write(to: session.appendingPathComponent("state.json"))
        try """
        [models."fixture/example-model"]
        max_context_size = 1_048_576
        [models.other]
        max_context_size = 131072
        """.write(to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let largePrompt = String(repeating: "x", count: 80_000)
        try Data(("""
        {"type":"profile.bind","modelAlias":"fixture/example-model","thinkingEffort":"high"}
        {"type":"turn.prompt","time":\(now),"input":"\(largePrompt)"}
        {"type":"usage.record","time":\(now),"usageScope":"turn","model":"example-model","usage":{"inputOther":60,"output":20,"inputCacheRead":30,"inputCacheCreation":10}}
        {"type":"usage.record","time":\(now),"usageScope":"turn","model":"example-model","usage":{"inputOther":10,"output":5,"inputCacheRead":90,"inputCacheCreation":0}}
        {"type":"token_counting.measured","tokens":105}
        """ + "\n").utf8).write(to: log)

        try writeLock(startedAt: now, holderHostname: "other.\(hostname)")
        let remote = await reader.read()
        expect(remote.sessions.first?.state == .interrupted, "ignore a lock from another host")
        try writeLock(startedAt: 1, holderHostname: hostname)
        let stale = await reader.read()
        expect(stale.sessions.first?.state == .interrupted, "a stale lock does not match a reused PID")
        try writeLock(startedAt: now + 1, holderHostname: hostname)
        let previous = await reader.read()
        expect(previous.sessions.first?.state == .interrupted, "a prior unfinished turn does not become active when the session is reopened")
        try writeLock(startedAt: now, holderHostname: hostname)
        let activity = await reader.read(includeHistory: true)
        let active = activity.sessions
        expect(active.map(\.id) == ["session-example"] && active.first?.title == "Fixture session"
               && active.first?.model == "example-model", "read the title and model for a live turn with a large prompt")
        expect(active.first?.state == .running && active.first?.reasoningEffort == "high" && active.first?.tokenUsage?.totalTokens == 225,
               "read the real thinking effort and sum the main agent's reported token usage")
        expect(active.first?.contextWindow == ThreadContextUsage(used: 105, capacity: 1_048_576),
               "pair the latest context count with the active model alias capacity")
        expect(activity.usage.todayTokens == 225 && activity.usage.daily.last?.tokens == 225
               && activity.usage.hourly.last?.tokens == 225, "group Kimi calls into the same daily and hourly usage buckets")

        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(("{\"type\":\"turn.ended\",\"continuation\":\"turn\"}\n"
            + "{\"type\":\"turn.ended\",\"continuation\":\"none\"}").utf8))
        let continuing = await reader.read().sessions
        expect(continuing == active, "continuations and incomplete records keep a live turn visible")
        try handle.write(contentsOf: Data("\n".utf8))
        let completed = await reader.read().sessions
        expect(completed.first?.state == .idle, "a completed turn stays in recent sessions while clearing activity")
        let cutoff = Date(timeIntervalSince1970: Double(now) / 1000)
        try handle.write(contentsOf: Data("{\"type\":\"prompt.completed\",\"reason\":\"completed\",\"time\":\(now),\"promptId\":\"one\"}\n".utf8))
        let success = await reader.read(completionsSince: cutoff)
        var feedback = KimiCompletionFeedback()
        expect(feedback.shouldPlay(completedPrompts: success.completedPrompts, soundEnabled: true)
               && !feedback.shouldPlay(completedPrompts: success.completedPrompts, soundEnabled: true),
               "play a successful completion once across repeated polls")
        let oldSuccess = await reader.read(completionsSince: cutoff.addingTimeInterval(1))
        expect(oldSuccess.completedPrompts.isEmpty, "launching later does not replay previous confirmations")
        try handle.write(contentsOf: Data("{\"type\":\"turn.prompt\",\"time\":\(now + 10)}\n".utf8))
        let resumed = await reader.read().sessions
        expect(resumed.first?.id == "session-example" && resumed.first?.tokenUsage?.totalTokens == 225,
               "incremental scans carry session totals over to the next turn")
        try handle.write(contentsOf: Data(("""
        {"type":"token_counting.rebased","tokens":35}
        {"type":"usage.record","time":\(now + 10),"usage":{"inputOther":1,"output":1,"inputCacheCreation":0}}
        """ + "\n").utf8))
        let rebasedSnapshot = await reader.read(includeHistory: true)
        let rebased = rebasedSnapshot.sessions
        expect(rebased.first?.contextWindow?.used == 35 && rebased.first?.tokenUsage?.totalTokens == nil
               && rebased.first?.tokenUsage?.inputOther == 71, "handle compaction and preserve unknown cache usage")
        expect(rebasedSnapshot.usage.todayTokens == 227 && rebasedSnapshot.usage.daily.last?.tokens == 227
               && rebasedSnapshot.usage.hourly.last?.tokens == 227 && rebasedSnapshot.usage.todayDayStart != nil,
               "missing cache read in one event does not wipe out aggregate Kimi daily or hourly totals")
        try Data(#"{"title":"Updated title"}"#.utf8).write(to: session.appendingPathComponent("state.json"), options: .atomic)
        let updatedTitle = await reader.read().sessions
        expect(updatedTitle.first?.title == "Updated title", "state.json cache refreshes when the metadata file changes")
        try fileManager.removeItem(at: lock)
        let exited = await reader.read().sessions
        expect(exited.first?.state == .interrupted, "a process exit without completion keeps the session as interrupted")
        try handle.write(contentsOf: Data("{\"type\":\"prompt.completed\",\"reason\":\"failed\",\"time\":\(now + 10),\"promptId\":\"two\"}\n".utf8))
        let failed = await reader.read(completionsSince: cutoff)
        expect(failed.sessions.first?.state == .failed && failed.completedPrompts == success.completedPrompts,
               "failed tasks remain visible without adding a success chime")
        try handle.write(contentsOf: Data("{\"type\":\"prompt.completed\",\"reason\":\"completed\",\"time\":\(now + 10),\"promptId\":\"three\"}\n".utf8))
        let whileMuted = await reader.read(completionsSince: cutoff, now: cutoff.addingTimeInterval(1))
        expect(whileMuted.sessions.first?.state == .idle && whileMuted.completedPrompts == ["session-example:three"],
               "a task completed between polls remains visible and eligible even after the lock goes away")
        expect(!feedback.shouldPlay(completedPrompts: whileMuted.completedPrompts, soundEnabled: false)
               && !feedback.shouldPlay(completedPrompts: whileMuted.completedPrompts, soundEnabled: true),
               "turning sound back on does not replay a completion observed while muted")
    }

    private static func checkKimiQuotaWindows() throws {
        func state(_ fields: String) throws -> KimiQuotaState {
            let body = #"{"code":0,"data":{"kind":"ok","quota":{"usages":{\#(fields)}}}}"#
            let windows = try KimiQuotaReader.decodeWindows(Data(body.utf8))
            return KimiQuotaState(windows: windows.reversed())
        }

        let current = try state(#"""
            "limit5h":{"usedRatio":0.05},
            "monthTotal":{"usedRatio":0.25,"resetAt":"2027-01-15T12:00:00.100Z"},
            "monthCode":{"usedRatio":0.25,"resetAt":"2027-01-15T12:00:00Z"}
        """#)
        expect(current.displayWindows.map(\.id) == [.monthTotal, .limit5h],
               "Kimi shows shared monthly and five-hour windows even when all usage is Code")
        expect(current.compactWindow?.remainingFraction == 0.75 && current.monthlyBreakdown?.otherUsed == 0,
               "the ring uses the shared balance and all-Code usage has no other consumption")

        var mixed = try state(#"""
            "limit5h":{"usedRatio":1,"resetAt":"2026-12-08T13:30:00.012Z"},
            "limit7d":{"usedRatio":0.25,"resetAt":"2026-12-12T13:30:00Z"},
            "monthTotal":{"usedRatio":0.5},
            "monthCode":{"usedRatio":0.125},
            "future":null
        """#)
        let windows = mixed.displayWindows
        expect(windows.map(\.id) == [.monthTotal, .limit7d, .limit5h], "Kimi retains a reported weekly limit")
        expect(windows.map(\.remainingFraction) == [0.5, 0.75, 0], "remaining percentages stay attached to their windows")
        expect(windows.suffix(2).allSatisfy { $0.resetsAt != nil }, "Kimi accepts both reset date formats")
        expect(windows.first?.resetsAt == nil, "Kimi retains quota with an unavailable reset time")
        expect(mixed.monthlyBreakdown?.codeUsed == 0.125 && mixed.monthlyBreakdown?.otherUsed == 0.375,
               "Kimi measures Code and other usage against the same monthly total")
        let reset = try Date.ISO8601FormatStyle().parse("2026-12-08T13:30:01Z")
        let before = reset.addingTimeInterval(-2)
        expect(mixed.isFiveHourExhausted(at: before) && mixed.compactWindow?.remainingFraction == 0.5,
               "the five-hour alert does not replace the monthly ring")
        expect(!mixed.isFiveHourExhausted(at: reset) && !current.isFiveHourExhausted(at: before),
               "a reset or nonempty five-hour window has no warning")
        mixed.error = .unavailable
        expect(!mixed.isFiveHourExhausted(at: before) && mixed.monthlyBreakdown == nil,
               "stale windows do not show a current alert or breakdown")

        let weekly = try state(#"""
            "limit5h":{"usedRatio":0.5},"limit7d":{"usedRatio":0.25},"monthCode":{"usedRatio":0.4}
        """#)
        expect(weekly.displayWindows.map(\.id) == [.limit7d, .limit5h] && weekly.compactWindow?.id == .limit7d,
               "weekly is the long window without a monthly total")
        let short = try state(#"""
            "limit5h":{"usedRatio":0.9999},"monthCode":{"usedRatio":0.7}
        """#)
        expect(short.compactWindow?.id == .limit5h && !short.isFiveHourExhausted(at: before),
               "the last fallback is five hours and a rounded zero does not mean exhausted")
        let orphan = try state(#" "monthCode":{"usedRatio":0.4} "#)
        expect(orphan.displayWindows.isEmpty && orphan.compactWindow == nil, "Code alone is never a quota")
        for code in ["null", #"{"usedRatio":"bad"}"#, #"{"usedRatio":1.1}"#, #"{"usedRatio":0.3}"#,
                     #"{"usedRatio":0.1,"resetAt":"2027-01-16T12:00:00Z"}"#] {
            let invalid = try state(#"""
                "monthTotal":{"usedRatio":0.2,"resetAt":"2027-01-15T12:00:00Z"},"monthCode":\#(code)
            """#)
            expect(invalid.compactWindow?.remainingFraction == 0.8 && invalid.monthlyBreakdown == nil,
                   "a missing, invalid, excessive or mismatched Code entry preserves the total without a breakdown")
        }
        let unavailable = #"{"code":0,"data":{"kind":"error","status":401}}"#
        expect((try? KimiQuotaReader.decodeWindows(Data(unavailable.utf8))) == nil,
               "Kimi rejects an upstream login failure inside an HTTP success")
    }

    private static func checkKimiQuotaEarlyExit(_ directory: URL) async throws {
        let bin = directory.appendingPathComponent("kimi-early-exit-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let stub = bin.appendingPathComponent("kimi")
        try "#!/bin/sh\nexit 1\n".write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let start = ProcessInfo.processInfo.systemUptime
        do {
            _ = try await KimiQuotaReader.readSnapshot(environment: ["PATH": bin.path], home: directory)
            expect(false, "an early-exiting kimi CLI must fail quota lookup")
        } catch KimiQuotaError.unavailable {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            expect(elapsed < 3, "an early-exiting kimi CLI fails promptly instead of waiting for the 8s timeout (took \(elapsed)s)")
        }
    }

    private static func checkExecutableSymlinkHandling(_ directory: URL) throws {
        let fm = FileManager.default
        let folder = directory.appendingPathComponent("symlink-check", isDirectory: true)
        let targetDir = folder.appendingPathComponent("dir", isDirectory: true)
        let targetBin = folder.appendingPathComponent("bin-tool")
        let dirLink = folder.appendingPathComponent("dir-link")
        let binLink = folder.appendingPathComponent("bin-link")
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        try "#!/bin/sh\nexit 0\n".write(to: targetBin, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetBin.path)
        try fm.createSymbolicLink(at: dirLink, withDestinationURL: targetDir)
        try fm.createSymbolicLink(at: binLink, withDestinationURL: targetBin)
        expect(!CodexExecutableLocator.isExecutableFile(at: dirLink), "a symlink to a directory is not an executable file")
        expect(CodexExecutableLocator.isExecutableFile(at: binLink), "a symlink to an executable file is accepted")
    }

    private static func checkKimiSubscriptionPlan() {
        let profile = #"{"code":0,"data":{"kind":"ok","userInfo":{"userLevel":2,"userLevelName":" Moderato "}}}"#
        expect(KimiQuotaReader.decodePlan(Data(profile.utf8)) == "Moderato",
               "Kimi displays the plan name returned by the account endpoint")
        let missingName = #"{"code":0,"data":{"kind":"ok","userInfo":{"userLevel":2}}}"#
        expect(KimiQuotaReader.decodePlan(Data(missingName.utf8)) == nil,
               "Kimi omits the badge when the API provides only a numeric level")
        let denied = #"{"code":0,"data":{"kind":"error","status":401}}"#
        expect(KimiQuotaReader.decodePlan(Data(denied.utf8)) == nil,
               "Kimi omits the badge when the account request fails")
    }

    private static func checkAgyUsage(_ directory: URL) throws {
        let fileManager = FileManager.default
        let fixture = directory.appendingPathComponent("agy-fixture", isDirectory: true)
        let logFolder = fixture.appendingPathComponent(
            ".gemini/antigravity-cli/brain/example/.system_generated/logs", isDirectory: true
        )
        try fileManager.createDirectory(at: logFolder, withIntermediateDirectories: true)
        let executable = fixture.appendingPathComponent("agy")
        let script = #"""
        #!/bin/sh
        case "$*" in
            --help) /bin/cat "$AGY_FIXTURE/help.txt" >&2 ;;
            'usage --json') /bin/cat "$AGY_FIXTURE/quota.json" ;;
            --settings*)
                [ -t 0 ] && [ -t 1 ] || exit 2
                hook=$(/usr/bin/printf '%s' "$2" | /usr/bin/plutil -extract statusLine.command raw -o - -) || exit 2
                /bin/sh -c "$hook" < "$AGY_FIXTURE/status.json" ;;
            *) exit 1 ;;
        esac
        """#
        try Data(script.utf8).write(to: executable)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let help = fixture.appendingPathComponent("help.txt")
        let quota = #"""
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
            {"name":"Gemini models","buckets":[
                {"name":"Weekly","window":"weekly","remaining_fraction":0.42,"reset_time":"2026-12-05T12:00:00Z"},
                {"name":"Five hours","window":"5h","remaining_fraction":1,"disabled":true},
                {"name":"Other","window":"other","remaining_fraction":0}
            ]}
        ]}}}
        """#
        try quota.write(to: fixture.appendingPathComponent("quota.json"), atomically: true, encoding: .utf8)
        try "Available subcommands:\n  usage    Show account quota usage\n"
            .write(to: help, atomically: true, encoding: .utf8)
        let environment = ["PATH": fixture.path, "AGY_FIXTURE": fixture.path]
        let compact = try AgyUsageReader.readSnapshot(environment: environment)
        let windows = compact.groups.flatMap(\.buckets)
        expect(windows.count == 3, "agy usage preserves the CLI's quota groups and windows")
        expect(windows.first?.fraction == 0.42 && windows.first?.resetsAt != nil,
               "agy quota decodes fractions and UTC reset timestamps")
        expect(windows.dropFirst().first?.isDisabled == true && windows.dropFirst().first?.fraction == nil,
               "agy disabled windows do not display their placeholder fractions")
        expect(windows.last?.fraction == 0, "agy depleted quota remains distinguishable from a disabled window")

        try "--settings    Session settings\nAvailable subcommands:\n  usage    Show account quota usage\n"
            .write(to: help, atomically: true, encoding: .utf8)
        let status = fixture.appendingPathComponent("status.json")
        try #"""
        {
          "email": " mira.work+test@example.test ", "plan_tier": " Google AI Pro ",
          "quota": {"gemini-weekly":{"remaining_fraction":0.25,"reset_time":"2026-12-06T12:00:00Z"}}
        }
        """#.write(to: status, atomically: true, encoding: .utf8)
        let expanded = try AgyUsageReader.readSnapshot(environment: environment)
        expect(expanded.account?.name == "mira.work+test" && expanded.account?.plan == "Google AI Pro",
               "the account row uses the full email local part and the reported subscription")
        expect(expanded.groups.first?.buckets.first?.fraction == 0.25,
               "the visible quota follows the same account status as the name and plan")
        expect(expanded.groups.first?.buckets.count == 3, "a partial status line preserves the available quota windows")
        let quotaFile = fixture.appendingPathComponent("quota.json")
        try fileManager.removeItem(at: quotaFile)
        try #"""
        {
          "email": "previous@example.test", "plan_tier": "Google AI Pro",
          "quota": {
            "gemini-weekly": {"remaining_fraction":0.995,"reset_time":"2026-12-06T12:00:00Z"},
            "gemini-5h": {"remaining_fraction":0.83,"reset_time":"2026-12-03T08:00:00Z"}
          }
        }
        """#.write(to: status, atomically: true, encoding: .utf8)
        let shared = try AgyUsageReader.readSnapshot(environment: environment)
        expect(shared.account?.name == "previous"
               && shared.groups.first?.buckets.map(\.fraction) == [0.995, 0.83],
               "a complete status line supplies the account and both quotas without a separate usage command")
        try quota.write(to: quotaFile, atomically: true, encoding: .utf8)
        try #"{"email":"second@example.test","plan_tier":"  "}"#.write(to: status, atomically: true, encoding: .utf8)
        let switched = try AgyUsageReader.readSnapshot(environment: environment)
        expect(switched.account?.name == "second" && switched.account?.plan == nil,
               "switching accounts replaces the name and clears the previous subscription")
        try #"{"plan_tier":"Google AI Pro"}"#.write(to: status, atomically: true, encoding: .utf8)
        let signedOut = try AgyUsageReader.readSnapshot(environment: environment)
        expect(signedOut.account == nil && signedOut.groups.first?.buckets.first?.fraction == 0.42,
               "absence of identity clears the account row while keeping available quota")

        try "Available subcommands:\n  models   List models\n"
            .write(to: help, atomically: true, encoding: .utf8)
        do {
            _ = try AgyUsageReader.readSnapshot(environment: environment)
            expect(false, "an old agy CLI cannot receive a positional usage command")
        } catch AgyQuotaError.unsupportedCLI { }

        let now = try Date.ISO8601FormatStyle().parse("2026-12-03T04:00:00Z")
        let log = logFolder.appendingPathComponent("transcript_full.jsonl")
        func row(
            _ date: String, type: String = "PLANNER_RESPONSE", source: String = "MODEL", status: String = "DONE",
            model: String = "example-a", content: String = ""
        ) -> String {
            #"{"created_at":"\#(date)","type":"\#(type)","source":"\#(source)","status":"\#(status)","model":"\#(model)","#
                + #""input_tokens":4,"output_tokens":3,"cache_read_tokens":2,"content":"\#(content)"}"#
        }
        let rows = [
            row("2026-12-02T15:59:59Z"),
            row("2026-12-03T00:00:00+08:00", content: String(repeating: "x", count: 70_000)),
            row("2026-12-03T01:00:00.125+08:00", status: "ERROR", model: "example-b"),
            row("2026-12-03T02:00:00+08:00", type: "CHECKPOINT", source: "SYSTEM"),
            row("2026-12-03T03:00:00+08:00", status: "RUNNING"),
            row("2026-12-03T03:01:00+08:00", status: "CANCELED", model: "example-c"),
            row("2026-12-03T03:02:00+08:00", status: "CANCELED", model: "invalid")
                .replacingOccurrences(of: #""input_tokens":4"#, with: #""input_tokens":-1"#),
            row("2026-12-03T03:03:00+08:00", status: "CANCELED", model: "missing")
                .replacingOccurrences(of: #""output_tokens":3,"#, with: ""),
            #"{"created_at":"2026-12-03T03:04:00+08:00","type":"PLANNER_RESPONSE","source":"MODEL","status":"CANCELED","model":"zero","input_tokens":0,"output_tokens":0}"#,
            row("2026-12-03T04:00:00+08:00", model: "partial")
        ]
        try rows.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.modificationDate: now], ofItemAtPath: log.path)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let usage = try AgyUsageReader.readToday(home: fixture, now: now, calendar: calendar)
        expect(Set(usage.models.keys) == ["example-a", "example-b", "example-c", "zero"],
               "agy usage uses local midnight and excludes checkpoints, running and uncommitted records")
        expect(usage.total == AgyTokenCounts(calls: 4, input: 12, output: 9, cacheRead: 6),
               "agy usage counts oversized, errored and canceled responses with valid counters")
        let empty = AgySessionDetails(title: nil, model: nil, counts: .init())
        let zero = AgySessionDetails(title: nil, model: nil, counts: usage.models["zero"] ?? .init())
        expect(empty.reportedCounts == nil && zero.reportedCounts?.totalTokens == 0,
               "only a recorded zero displays as zero in an AGY row")
    }

    private static func configure(_ directory: URL, _ configuration: JSONObject = [:]) throws {
        try JSONSerialization.data(withJSONObject: configuration)
            .write(to: directory.appendingPathComponent("config.json"), options: .atomic)
    }

    private static func checkAgyUsageHistory(_ directory: URL) async throws {
        let home = directory.appendingPathComponent("agy-history", isDirectory: true)
        let data = home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        let id = UUID()
        let logDirectory = data.appendingPathComponent(
            "brain/\(id.uuidString.lowercased())/.system_generated/logs", isDirectory: true
        )
        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let log = logDirectory.appendingPathComponent("transcript_full.jsonl")
        let now = try Date.ISO8601FormatStyle().parse("2026-12-03T04:00:00Z")
        let calendar = CodexUsageTimeline.calendar(timeZone: TimeZone(secondsFromGMT: 8 * 3600)!)
        func record(_ date: String, input: Int, status: String = "DONE") -> String {
            #"{"type":"PLANNER_RESPONSE","source":"MODEL","status":"\#(status)","model":"fixture-model","created_at":"\#(date)","input_tokens":\#(input),"cache_read_tokens":5,"output_tokens":2}"# + "\n"
        }
        let records = record("2026-11-03T02:00:00Z", input: 1)
            + record("2026-12-02T15:59:59Z", input: 3)
            + record("2026-12-02T16:00:00Z", input: 7)
            + record("2026-12-03T05:00:00Z", input: 80)
        try records.write(to: log, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: log.path)

        var database: OpaquePointer?
        let dbPath = data.appendingPathComponent("conversation_summaries.db").path
        guard sqlite3_open(dbPath, &database) == SQLITE_OK, let database else {
            expect(false, "open AGY title fixture")
            sqlite3_close(database)
            return
        }
        let sql = """
        CREATE TABLE conversation_summaries(conversation_id TEXT PRIMARY KEY, title TEXT, preview TEXT,
            last_modified_time TEXT, last_user_input_time TEXT, nesting_depth INTEGER);
        INSERT INTO conversation_summaries VALUES ('\(id.uuidString.lowercased())', 'Fixture session', '',
            '2026-12-03 03:59:25.871672+00:00', '2026-12-02 16:00:00+00:00', 0);
        """
        expect(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK, "write AGY title fixture")
        sqlite3_close(database)

        let conversations = data.appendingPathComponent("conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: conversations, withIntermediateDirectories: true)
        var conversation: OpaquePointer?
        let conversationPath = conversations.appendingPathComponent(id.uuidString.lowercased() + ".db").path
        defer { sqlite3_close(conversation) }
        guard sqlite3_open(conversationPath, &conversation) == SQLITE_OK else {
            expect(false, "open AGY context fixture")
            return
        }
        func varint(_ value: UInt64) -> [UInt8] {
            var remaining = value
            var bytes: [UInt8] = []
            while remaining >= 128 {
                bytes.append(UInt8(remaining & 127) | 128)
                remaining >>= 7
            }
            return bytes + [UInt8(remaining)]
        }
        func message(_ field: UInt8, _ bytes: [UInt8]) -> [UInt8] {
            [field << 3 | 2] + varint(UInt64(bytes.count)) + bytes
        }
        func context(used: UInt64, capacity: UInt64) -> String {
            let window = [UInt8(8)] + varint(used) + [32] + varint(capacity)
            let request = message(5, Array("Fixture prompt".utf8)) + message(10, window)
            return message(1, message(9, request)).map { String(format: "%02x", $0) }.joined()
        }
        let contextFixture = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB NOT NULL);
        INSERT INTO gen_metadata VALUES (0, X'\(context(used: 60, capacity: 400))');
        INSERT INTO gen_metadata VALUES (1, X'\(context(used: 120, capacity: 400))');
        """
        expect(sqlite3_exec(conversation, contextFixture, nil, nil, nil) == SQLITE_OK,
               "write AGY context fixture into the WAL")

        let session = AgyActivity.Session(id: AgyActivity.sessionID(for: id), conversationID: nil, model: nil)
        let reader = AgyLocalUsageReader()
        let compact = await reader.read(sessions: [session], scope: .today, home: home, now: now, calendar: calendar)
        expect(compact.todayTokens == 14 && compact.history == nil && compact.sessions.isEmpty,
               "AGY reports today's total without loading chart or session data")
        expect(compact.today?.start == calendar.startOfDay(for: now),
               "AGY's live usage is tagged with the local day it represents")
        expect(CodexDisplayPolicy.combinedTodayTokens(codex: 61, agy: compact.todayTokens) == 75,
               "today's header includes usage from both providers")
        expect(CodexDisplayPolicy.combinedTodayTokens(codex: nil, agy: compact.todayTokens) == 14
               && CodexDisplayPolicy.combinedTodayTokens(codex: 61, agy: nil) == 61
               && CodexDisplayPolicy.combinedTodayTokens(codex: nil, agy: nil) == nil,
               "today's header handles providers that have not reported usage")
        expect(CodexDisplayPolicy.combinedTodayTokens(codex: .max, agy: 14) == .max,
               "today's combined usage saturates at Int64.max")

        let first = await reader.read(sessions: [session], scope: .history, home: home, now: now, calendar: calendar)
        expect(first.history?.daily.count == 30 && first.history?.hourly.count == 48,
               "AGY fills both chart ranges through the current interval")
        expect(first.history?.daily.last?.start == "2026-12-03" && first.history?.daily.last?.counts.totalTokens == 14
               && first.today == compact.today && first.today?.counts == first.history?.daily.last?.counts,
               "AGY chart and header agree on today's usage, cutting at local midnight and excluding future records")
        expect(first.history?.daily.reduce(Int64(0), { $0 + $1.counts.totalTokens }) == 24,
               "AGY drops records outside the 30-day chart")
        expect(first.history?.hourly.filter { $0.counts.calls > 0 }.map { $0.counts.totalTokens } == [10, 14],
               "AGY hourly usage keeps the adjacent buckets around local midnight")
        expect(first.sessions[session.id]?.title == "Fixture session" && first.sessions[session.id]?.model == "fixture-model",
               "legacy active markers resolve the actual AGY title and model from local state")
        expect(first.sessions[session.id]?.counts.totalTokens == 32,
               "a live session includes its own older usage outside the chart")
        expect(first.sessions[session.id]?.contextWindow == ThreadContextUsage(used: 120, capacity: 400),
               "an AGY row reads the latest recorded window from the WAL, apart from cumulative tokens")

        let handle = try FileHandle(forWritingTo: log)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(record("2026-12-02T16:00:00Z", input: 33, status: "CANCELED").utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(1)], ofItemAtPath: log.path)
        let refreshedContext = "INSERT INTO gen_metadata VALUES (2, X'\(context(used: 5, capacity: 500))');"
        expect(sqlite3_exec(conversation, refreshedContext, nil, nil, nil) == SQLITE_OK,
               "write an updated context budget")
        let recent = await reader.read(sessions: [], scope: .recentSessions, home: home, now: now, calendar: calendar)
        expect(recent.todayTokens == 40 && recent.history == nil,
               "AGY today usage updates when the dashboard chart is folded")
        expect(recent.sessions[session.id]?.contextWindow?.usedPercent == 1,
               "live AGY context reflects a subsequent committed window change")
        expect(sqlite3_exec(conversation, "INSERT INTO gen_metadata VALUES (3, X'0A81');", nil, nil, nil) == SQLITE_OK,
               "write a truncated context record")
        let rewritten = await reader.read(sessions: [], scope: .history, home: home, now: now, calendar: calendar)
        expect(rewritten.history?.daily.last?.counts.totalTokens == 40 && rewritten.history?.daily.reduce(Int64(0), {
            $0 + $1.counts.totalTokens
        }) == 40, "a regenerated AGY transcript replaces its previous usage")
        expect(rewritten.sessions[session.id]?.title == "Fixture session"
               && rewritten.sessions[session.id]?.updatedAt == agyDate("2026-12-03T03:59:25.871672Z"),
               "a completed AGY session remains available with its summary timestamp and without a running marker")
        expect(rewritten.sessions[session.id]?.contextWindow == nil,
               "a malformed latest record leaves the context ring unavailable")
        expect(rewritten.sessions[session.id]?.reportedCounts == AgyTokenCounts(calls: 1, input: 33, output: 2, cacheRead: 5)
               && rewritten.history?.hourly.reduce(0, { $0 + $1.counts.totalTokens }) == 40,
               "a canceled response appears once in the session, header and both charts after repeated reads")
    }

    private static func events(_ directory: URL) -> [String] {
        ((try? String(contentsOf: directory.appendingPathComponent("events"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    private static func waitUntil(_ description: String, _ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while !condition(), ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        expect(condition(), description)
    }

    private static func checkServerRequestRejection(_ directory: URL) async throws {
        try configure(directory)
        let client = CodexAppServerClient()
        defer { client.stop() }
        try await client.start()
        // The fixture sends an approval request with the pending RPC's numeric
        // ID and a tool request with a string ID before replying to this RPC.
        let result = try await client.request(method: "fixture/server-requests", timeout: 2)
        expect(result.bool("rejectedBoth") == true,
               "server approvals and tool requests must be rejected without consuming the pending RPC")
        let ping = try await client.request(method: "fixture/ping", timeout: 2)
        expect(ping.bool("ok") == true, "rejecting server requests must preserve the connection")
    }

    private static func checkOutputEOF(_ directory: URL) async throws {
        try configure(directory)
        let client = CodexAppServerClient()
        defer { client.stop() }
        try await client.start()
        _ = try await client.request(method: "fixture/close-output")
        do {
            _ = try await client.request(method: "fixture/ping", timeout: 0.3)
            expect(false, "closed stdout must reject requests")
        } catch CodexAppServerError.requestTimedOut {
            expect(false, "stdout EOF must immediately invalidate a still-running child")
        } catch { }
        try await client.start()
        do {
            let result = try await client.request(method: "fixture/ping", timeout: 0.3)
            expect(result.bool("ok") == true, "a connection with closed stdout can restart")
        } catch {
            expect(false, "a connection with closed stdout can restart: \(error)")
        }
    }

    private static func checkStoppedRefresh(_ directory: URL) async throws {
        try configure(directory, ["stallAccount": true])
        let before = events(directory)
        let model = CodexStatusViewModel()
        model.refresh()
        try await waitUntil("full refresh reaches account/read") {
            events(directory).filter { $0 == "account/read" }.count
                > before.filter { $0 == "account/read" }.count
        }
        model.refresh() // Coalesce a second refresh while the first one awaits its RPC.
        model.stop()
        try await Task.sleep(nanoseconds: 250_000_000)
        expect(!model.isRefreshing, "stop immediately clears the refreshing indicator")
        expect(events(directory).filter { $0 == "launch" }.count
               == before.filter { $0 == "launch" }.count + 1,
               "a queued refresh must not restart the server after stop")
        expect(model.snapshot.lastUpdated == nil, "stopped refresh cannot publish a stale snapshot")
        model.stop()
        try configure(directory)
        model.start()
        try await waitUntil("the model can start again after stop") {
            model.snapshot.lastUpdated != nil && !model.isRefreshing
        }
        model.stop()
    }

    private static func checkAccountChange(_ directory: URL) async throws {
        let weekly: JSONObject = ["usedPercent": 30, "windowDurationMins": 10_080, "resetsAt": 2_000_000_000]
        let fiveHours: JSONObject = ["usedPercent": 5, "windowDurationMins": 300, "resetsAt": 1_999_999_000]
        try configure(directory, [
            "account": ["type": "chatgpt", "email": "old@fixture.invalid", "planType": "plus"],
            "tokens": 111,
            "rateLimits": ["planType": "plus", "primary": fiveHours, "secondary": weekly]
        ])
        var initial = CodexSnapshot.initial
        initial.account = AccountSummary(authType: "chatgpt", planType: nil, requiresOpenAIAuth: false)
        initial.profileIdentity = ProfileIdentitySummary(displayName: "Previous account", avatarData: Data([1]))
        let model = CodexStatusViewModel(initialSnapshot: initial)
        defer { model.stop() }
        model.refresh()
        try await waitUntil("initial account refresh completes") { !model.isRefreshing }
        expect(model.snapshot.usage.lifetimeTokens == 111, "initial account usage loads")
        expect(model.snapshot.rateLimit?.displayWindows.map(\.windowDurationMinutes) == [10_080, 300],
               "the Plus fixture displays the reported weekly and five-hour windows in that order")
        try configure(directory, [
            "account": ["type": "chatgpt", "email": "new@fixture.invalid", "planType": "pro"],
            "tokens": 222,
            "rateLimits": ["planType": "pro", "primary": weekly]
        ])
        model.refresh()
        try await waitUntil("switched account refresh completes") { !model.isRefreshing }
        expect(model.snapshot.usage.lifetimeTokens == 222,
               "account/read identity changes invalidate the previous account usage cache without a notification")
        expect(model.snapshot.profileIdentity == .empty,
               "a changed account cannot retain another account's name or avatar after a profile failure")
        expect(model.snapshot.account.planType == "pro"
               && model.snapshot.rateLimit?.displayWindows.map(\.windowDurationMinutes) == [10_080],
               "switching to a Pro fixture with a single window drops the Plus five-hour quota")
        try configure(directory, ["account": NSNull()])
        model.refresh()
        try await waitUntil("logout refresh completes") { !model.isRefreshing }
        expect(model.snapshot.account == .empty && model.snapshot.profileIdentity == .empty,
               "logout clears account identity")
    }

    private static func checkStoppedActivity(_ directory: URL) async throws {
        try configure(directory, ["stallThreadAfter": 1])
        let initialThreadRequests = events(directory).filter { $0 == "thread/list" }.count
        let model = CodexStatusViewModel()
        model.start()
        defer { model.stop() }
        try await waitUntil("the activity poll waits for thread/list after the initial refresh") {
            events(directory).filter { $0 == "thread/list" }.count == initialThreadRequests + 2
        }
        expect(model.snapshot.todayThreadTokens == nil, "activity fixture has not scanned local usage yet")
        model.stop()
        try await Task.sleep(nanoseconds: 250_000_000)
        expect(model.snapshot.todayThreadTokens == nil,
               "cancelling a pending activity RPC must not begin a detached usage scan after stop")
        await model.refreshDailyThreadTokens()
        expect(model.snapshot.todayThreadTokens == nil,
               "direct local usage refresh also respects an explicit stop")
    }

    private static func checkExpansionRefresh(_ directory: URL) async throws {
        try configure(directory)
        let model = CodexStatusViewModel()
        defer { model.stop() }
        func quotaRequests() -> Int {
            events(directory).filter { $0 == "account/rateLimits/read" }.count
        }
        let before = quotaRequests()
        model.refreshIfStale()
        model.refreshIfStale()
        try await waitUntil("first expansion refresh completes") { !model.isRefreshing }
        expect(quotaRequests() == before + 1, "expansion does not queue another pending quota refresh")

        let lastUpdate = model.snapshot.lastUpdated ?? Date()
        model.refreshIfStale(now: lastUpdate.addingTimeInterval(59))
        expect(!model.isRefreshing, "expansion within one minute uses the cached quota")

        model.refreshIfStale(now: Date().addingTimeInterval(60))
        try await waitUntil("expansion after the cooldown completes") { !model.isRefreshing }
        expect(quotaRequests() == before + 2, "expansion after one minute requests quota again")
    }

    private static func checkDisplacedThreads(_ directory: URL) async throws {
        let sessions = directory.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let running = UUID().uuidString.lowercased()
        let waiting = UUID().uuidString.lowercased()
        let expired = UUID().uuidString.lowercased()
        let now = Date()
        func row(_ id: String, source: String, archived: Bool = false, subagent: Bool = false) throws -> JSONObject {
            let path = sessions.appendingPathComponent("rollout-\(id).jsonl")
            let kind = subagent ? "subagent" : "user"
            var log = """
            {"type":"session_meta","payload":{"id":"\(id)","source":"\(source)","thread_source":"\(kind)"}}
            {"type":"event_msg","payload":{"type":"task_started"}}
            """ + "\n"
            if id == waiting || id == expired {
                log += #"{"type":"response_item","payload":{"type":"function_call","name":"request_user_input","call_id":"q"}}"# + "\n"
            }
            try log.write(to: path, atomically: true, encoding: .utf8)
            if id == waiting || id == expired {
                let date = now.addingTimeInterval(id == expired ? -49 * 3600 : -3600)
                try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path.path)
            }
            return ["id": id, "source": source, "path": path.path, "archived": archived, "model": "fixture"]
        }
        let page: [JSONObject] = (0..<CodexDisplayPolicy.recentThreadFetchLimit).map {
            ["id": "recent-\($0)", "source": "exec"]
        }
        let live = try row(running, source: "cli")
        let paused = try row(waiting, source: "exec")
        let old = try row(expired, source: "vscode")
        let archived = try row(UUID().uuidString.lowercased(), source: "vscode", archived: true)
        let child = try row(UUID().uuidString.lowercased(), source: "cli", subagent: true)
        let rows = page + [live, paused, archived, child]
        let model = CodexStatusViewModel()
        defer { model.stop() }
        func refresh(_ threads: [JSONObject]) async throws {
            try configure(directory, ["threads": threads])
            model.refresh()
            try await waitUntil("thread refresh completes") { !model.isRefreshing }
        }
        try await refresh(rows)
        await model.refreshDailyThreadTokens()
        let initial = model.snapshot.recentThreads
        let ordered = DashboardConversation.ordered(codex: initial, agy: [:], runningAgy: [])
        expect(initial.count == page.count + 2 && ordered.first?.codexThread?.id == running
               && initial.first(where: { $0.id == waiting })?.executionState == .waitingForInput,
               "cold discovery recovers active rows beyond the first page, excluding archived threads and children")
        try await refresh([live, old] + page + [paused])
        try await refresh(rows)
        await model.refreshDailyThreadTokens()
        let active = model.snapshot.recentThreads
        expect(!active.contains { $0.id == expired }, "a displaced wait beyond the 48 hourly buckets is not pinned")
        expect(active.filter { $0.id == running }.count == 1 && active.last(where: { $0.id == running })?.model == "fixture"
               && events(directory).filter { $0.hasPrefix("supplement ") }.count == 1,
               "moving in and out of the first page preserves one resolved row without another lookup")
        let runningPath = sessions.appendingPathComponent("rollout-\(running).jsonl")
        let temporary = runningPath.appendingPathExtension("moving")
        try FileManager.default.moveItem(at: runningPath, to: temporary)
        try await refresh(rows)
        let previous = Dictionary(uniqueKeysWithValues: model.snapshot.recentThreads.map { ($0.id, $0.executionState) })
        expect(previous[running] == .running, "a missing rollout for one poll preserves its last active state")
        try FileManager.default.moveItem(at: temporary, to: runningPath)
        let handle = try FileHandle(forWritingTo: runningPath)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((#"{"type":"event_msg","payload":{"type":"task_complete"}}"# + "\n").utf8))
        try handle.close()
        try await refresh(rows)
        expect(CodexDisplayPolicy.completedThreadIDs(previousStates: previous, currentThreads: model.snapshot.recentThreads) == [running],
               "a displaced task publishes its terminal transition")
        try await refresh(rows)
        expect(!model.snapshot.recentThreads.contains { $0.id == running }
               && model.snapshot.recentThreads.contains { $0.id == waiting },
               "the completed overflow row retires and the waiting row stays visible")

        let waitingPath = sessions.appendingPathComponent("rollout-\(waiting).jsonl")
        let archive = directory.appendingPathComponent("archived_sessions")
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: waitingPath, to: archive.appendingPathComponent(waitingPath.lastPathComponent))
        try await refresh(page)
        try await refresh(page)
        try await refresh(page)
        expect(model.snapshot.recentThreads.count == page.count,
               "moving a waiting rollout to the archive releases its pinned row")
    }

    private static func checkProfileDownloadLimits() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ProfileResponseFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let account = Data(#"{"chatgpt_account_id":"fixture"}"#.utf8).base64EncodedString()
        let token = "e30.\(account).fixture"
        for avatar in [false, true] {
            ProfileResponseFixture.configure(avatar ? .oversizedAvatar : .oversizedProfile)
            let result = await CodexProfileIdentityProvider.load(authToken: token, session: session)
            expect(result.retrySoon && result.identity.avatarData == nil,
                   "oversized \(avatar ? "avatar" : "profile") response fails without an image")
            expect(ProfileResponseFixture.bytesSent < ProfileResponseFixture.responseSize,
                   "\(avatar ? "avatar" : "profile") size limit cancels the download before receiving its entire body")
        }
        ProfileResponseFixture.configure(.unauthorized)
        let unauthorized = await CodexProfileIdentityProvider.load(authToken: token, session: session)
        expect(unauthorized.authorizationRejected,
               "authentication rejection is detected without downloading even a large error body")
        ProfileResponseFixture.configure(.success)
        let success = await CodexProfileIdentityProvider.load(authToken: token, session: session)
        expect(success.isRemoteProfile && !success.retrySoon && success.identity.displayName == "Fixture"
               && success.identity.avatarData != nil, "bounded downloads preserve valid profiles and avatars")
    }

    private static func checkApplicationShutdown(_ directory: URL) async throws {
        let pidURL = directory.appendingPathComponent("shutdown-child-pid")
        let descendantURL = directory.appendingPathComponent("shutdown-grandchild-pid")
        for (stopFirst, fork) in [(false, false), (true, false), (false, true), (true, true)] {
            try configure(directory, ["shutdownFork": fork])
            try? FileManager.default.removeItem(at: pidURL)
            try? FileManager.default.removeItem(at: descendantURL)
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            helper.arguments = ["--shutdown-child-fixture"] + (stopFirst ? ["--stop-first"] : [])
            helper.standardInput = FileHandle.nullDevice
            helper.standardOutput = FileHandle.nullDevice
            helper.standardError = FileHandle.nullDevice
            try helper.run()
            defer { if helper.isRunning { kill(helper.processIdentifier, SIGKILL) } }
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while helper.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            expect(!helper.isRunning, "application shutdown finishes within its bounded grace period")
            if !helper.isRunning { expect(helper.terminationStatus == 0, "shutdown fixture exits successfully") }
            let pid = try String(contentsOf: pidURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let child = Int32(pid) else { throw CodexAppServerError.invalidResponse }
            let exited = kill(child, 0) == -1 && errno == ESRCH
            if !exited { kill(child, SIGKILL) }
            expect(exited, "parent exit reaps a TERM-resistant \(stopFirst ? "already-stopping" : "active") app-server")
            if fork {
                let text = try String(contentsOf: descendantURL, encoding: .utf8)
                guard let descendant = Int32(text) else { throw CodexAppServerError.invalidResponse }
                let deadline = ProcessInfo.processInfo.systemUptime + 1
                while kill(descendant, 0) == 0, ProcessInfo.processInfo.systemUptime < deadline {
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
                let exited = kill(descendant, 0) == -1 && errno == ESRCH
                if !exited { kill(descendant, SIGKILL) }
                expect(exited, "shutdown also terminates a server whose launcher exited first (stopping=\(stopFirst))")
            }
        }
    }

    private static func checkLauncherTermination(_ directory: URL) async throws {
        try configure(directory, ["shutdownFork": true])
        let pidURL = directory.appendingPathComponent("shutdown-grandchild-pid")
        try? FileManager.default.removeItem(at: pidURL)
        let client = CodexAppServerClient()
        defer { client.stop() }
        try await client.start()
        _ = try await client.request(method: "fixture/pause-for-shutdown")
        guard let descendant = Int32(try String(contentsOf: pidURL, encoding: .utf8)) else {
            throw CodexAppServerError.invalidResponse
        }
        defer { if kill(descendant, 0) == 0 { kill(descendant, SIGKILL) } }
        client.stop()
        try await client.start()
        _ = try await client.request(method: "fixture/ping")
        try await waitUntil("stop terminates the launcher and its remaining server") {
            kill(descendant, 0) == -1 && errno == ESRCH
        }
        let ping = try await client.request(method: "fixture/ping")
        expect(ping.bool("ok") == true, "retiring the old process group preserves the replacement connection")
    }
}

/// Delivers a response without Content-Length in small chunks, so a limit
/// checked only after URLSession.data(for:) finishes cannot pass this check.
private final class ProfileResponseFixture: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    enum Mode { case oversizedProfile, oversizedAvatar, success, unauthorized }
    private static var mode = Mode.oversizedProfile
    private static var sent = 0
    static let responseSize = 8 * 1_024 * 1_024
    static var bytesSent: Int { lock.withLock { sent } }
    static func configure(_ newMode: Mode) { lock.withLock { mode = newMode; sent = 0 } }
    private let stateLock = NSLock()
    private var stopped = false
    private var sentForRequest = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let mode = Self.lock.withLock { Self.mode }
        let isProfile = request.url!.path.contains("profiles")
        var headers = ["Content-Type": isProfile ? "application/json" : "image/png"]
        if mode == .unauthorized { headers["Content-Length"] = String(Self.responseSize) }
        let response = HTTPURLResponse(url: request.url!, statusCode: mode == .unauthorized ? 401 : 200,
            httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if mode == .unauthorized {
            sendChunk()
        } else if mode != .oversizedProfile && isProfile {
            client?.urlProtocol(self, didLoad: Data(#"{"profile":{"display_name":"Fixture","profile_picture_url":"https://fixture.invalid/avatar"}}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } else if mode == .success {
            let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a6X8AAAAASUVORK5CYII=")!
            client?.urlProtocol(self, didLoad: pixel)
            client?.urlProtocolDidFinishLoading(self)
        } else {
            sendChunk()
        }
    }
    override func stopLoading() { stateLock.withLock { stopped = true } }
    private func sendChunk() {
        guard !stateLock.withLock({ stopped }) else { return }
        let size = min(64 * 1_024, Self.responseSize - sentForRequest)
        guard size > 0 else { client?.urlProtocolDidFinishLoading(self); return }
        sentForRequest += size
        Self.lock.withLock { Self.sent += size }
        client?.urlProtocol(self, didLoad: Data(repeating: 32, count: size))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { self.sendChunk() }
    }
}
