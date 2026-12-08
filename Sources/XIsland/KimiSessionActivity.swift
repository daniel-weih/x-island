import Darwin
import Foundation

struct KimiSession: Equatable, Sendable {
    let id: String
    let title: String?
    let model: String?
    let updatedAt: Date
    var state: ThreadExecutionState = .running
    var reasoningEffort: String? = nil
    var contextWindow: ThreadContextUsage? = nil
    var tokenUsage: KimiSessionTokenUsage? = nil

    var shortModelName: String? {
        guard let name = model?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        let path = name.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let identifier = path.last ?? Substring(name)
        guard !identifier.isEmpty else { return name }
        let prefix = "kimi-"
        if identifier.lowercased().hasPrefix(prefix), identifier.count > prefix.count {
            return String(identifier.dropFirst(prefix.count))
        }
        return path.count == 2 && path[0].lowercased() == "kimi-code" ? String(identifier) : name
    }
}

struct KimiLocalUsage: Equatable, Sendable {
    var todayTokens: Int64?
    var todayDayStart: Date? = nil
    var daily: [DailyUsageBucket] = []
    var hourly: [HourlyUsageBucket] = []
}

struct KimiActivitySnapshot: Equatable, Sendable {
    var sessions: [KimiSession] = []
    var usage = KimiLocalUsage()
    var completedPrompts: Set<String> = []
}

struct KimiCompletionFeedback {
    private var observed = Set<String>()

    mutating func shouldPlay(completedPrompts: Set<String>, soundEnabled: Bool) -> Bool {
        let hasNewCompletion = !completedPrompts.isSubset(of: observed)
        observed.formUnion(completedPrompts)
        return soundEnabled && hasNewCompletion
    }
}

struct KimiSessionTokenUsage: Decodable, Equatable, Sendable {
    let inputOther: Int64
    let output: Int64
    let inputCacheRead: Int64?
    let inputCacheCreation: Int64

    var isValid: Bool {
        inputOther >= 0 && output >= 0 && inputCacheCreation >= 0 && (inputCacheRead ?? 0) >= 0
    }

    var totalTokens: Int64? {
        guard let inputCacheRead else { return nil }
        return Self.sum(Self.sum(inputOther, output), Self.sum(inputCacheRead, inputCacheCreation))
    }

    /// Aggregate timeline buckets count reported fields even when a single record
    /// omits `inputCacheRead`, so one incomplete event cannot wipe out an hour or day.
    var countedTokens: Int64 {
        Self.sum(Self.sum(inputOther, output), Self.sum(inputCacheRead ?? 0, inputCacheCreation))
    }

    func adding(_ other: Self) -> Self {
        let cacheRead: Int64?
        if let inputCacheRead, let otherCacheRead = other.inputCacheRead {
            cacheRead = Self.sum(inputCacheRead, otherCacheRead)
        } else {
            cacheRead = nil
        }
        return Self(
            inputOther: Self.sum(inputOther, other.inputOther), output: Self.sum(output, other.output),
            inputCacheRead: cacheRead, inputCacheCreation: Self.sum(inputCacheCreation, other.inputCacheCreation)
        )
    }

    static func sumTokens(_ left: Int64, _ right: Int64) -> Int64 {
        sum(left, right)
    }

    private static func sum(_ left: Int64, _ right: Int64) -> Int64 {
        let (value, overflow) = left.addingReportingOverflow(right)
        return overflow ? .max : value
    }
}

actor KimiSessionActivity {
    private struct Lock: Decodable {
        let pid: pid_t
        let hostname: String
        let startedAt: Int64
    }

    private struct Metadata: Decodable {
        let title: String?
        let archived: Bool?
    }

    private struct Event: Decodable {
        let type: String
        let time: Int64?
        let model: String?
        let modelAlias: String?
        let continuation: String?
        let thinkingEffort: String?
        let tokens: Int64?
        let usageScope: String?
        let usage: KimiSessionTokenUsage?
        let promptId: String?
        let reason: String?
    }

    private struct Completion {
        let id: String
        let date: Date
    }

    private struct Wire {
        let fileNumber: UInt64
        var size: UInt64 = 0
        var modifiedAt: Date?
        var offset: UInt64 = 0
        var turnStart: Int64?
        var lastTurnAt: Date?
        var state: ThreadExecutionState = .unknown
        var completion: Completion?
        var model: String?
        var modelAlias: String?
        var reasoningEffort: String?
        var contextTokens: Int64?
        var tokenUsage: KimiSessionTokenUsage?
        var usageByHour: [Date: Int64] = [:]

        mutating func consume(_ event: Event, calendar: Calendar) {
            let date = event.time.map { Date(timeIntervalSince1970: Double($0) / 1000) }
            switch event.type {
            case "turn.prompt":
                turnStart = event.time
                lastTurnAt = date ?? lastTurnAt
                state = .running
            case "turn.ended" where event.continuation != "turn",
                 "prompt.completed", "prompt.aborted", "prompt.canceled":
                turnStart = nil
                lastTurnAt = date ?? lastTurnAt
                switch event.reason {
                case "completed": state = .idle
                case "failed", "error": state = .failed
                case "cancelled", "canceled", "interrupted", "aborted": state = .interrupted
                default:
                    if event.type != "prompt.aborted" && event.type != "prompt.canceled" {
                        state = .idle
                    } else if state != .failed {
                        state = .interrupted
                    }
                }
                if event.type == "prompt.completed", event.reason == "completed", let date, let id = event.promptId {
                    completion = Completion(id: id, date: date)
                }
            case "profile.bind":
                if modelAlias != event.modelAlias { contextTokens = nil }
                modelAlias = event.modelAlias
                model = event.modelAlias
                reasoningEffort = event.thinkingEffort.map(CodexDisplayPolicy.reasoningEffortLabel)
            case "usage.record":
                if let usage = event.usage, usage.isValid {
                    tokenUsage = tokenUsage.map { $0.adding(usage) } ?? usage
                    if let date, let hour = calendar.dateInterval(of: .hour, for: date)?.start {
                        let counted = usage.countedTokens
                        usageByHour[hour] = usageByHour[hour].map { KimiSessionTokenUsage.sumTokens($0, counted) } ?? counted
                    }
                }
                if event.usageScope == "turn" || event.usageScope == nil {
                    model = event.model ?? model
                }
            case "token_counting.measured", "token_counting.turn_recorded",
                 "token_counting.rebased", "token_counting.truncated":
                if let tokens = event.tokens, tokens >= 0 { contextTokens = tokens }
            case "context.clear":
                contextTokens = 0
            default:
                break
            }
        }
    }

    private struct CachedConfig {
        let fileNumber: UInt64
        let size: UInt64
        let modifiedAt: Date
        let capacities: [String: Int64]
    }

    private struct CachedMetadata {
        let fileNumber: UInt64
        let size: UInt64
        let modifiedAt: Date
        let metadata: Metadata?
    }

    private let dataDirectory: URL
    private let decoder = JSONDecoder()
    private var wires: [URL: Wire] = [:]
    private var cachedConfig: CachedConfig?
    private var cachedMetadata: [URL: CachedMetadata] = [:]
    private var timeZone: TimeZone?

    init(dataDirectory: URL? = nil) {
        self.dataDirectory = dataDirectory
            ?? ProcessInfo.processInfo.environment["KIMI_CODE_HOME"].flatMap {
                $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true)
            }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".kimi-code", isDirectory: true)
    }

    func read(
        includeHistory: Bool = false, completionsSince: Date? = nil, now: Date = .now,
        calendar: Calendar = CodexUsageTimeline.calendar()
    ) -> KimiActivitySnapshot {
        if timeZone != calendar.timeZone {
            wires.removeAll()
            timeZone = calendar.timeZone
        }
        let locks = activeLocks()
        let candidates = sessionFiles()
        let today = calendar.startOfDay(for: now)
        let historyStart = calendar.date(byAdding: .day, value: 1 - CodexDailyTokenUsageReader.recentDayCount, to: today) ?? today
        let usageStart = includeHistory ? historyStart : today
        let completionCutoff = completionsSince ?? .distantFuture
        let capacities = modelContextCapacities()
        var result = KimiActivitySnapshot()
        var hourly: [Date: Int64] = [:]
        var listed = Set<String>()
        for candidate in candidates {
            if Task.isCancelled { return result }
            let lock = locks[candidate.id]
            let hasRoom = result.sessions.count < CodexDisplayPolicy.recentThreadFetchLimit
            guard hasRoom || lock != nil || candidate.modifiedAt >= min(usageStart, completionCutoff),
                  listed.insert(candidate.id).inserted, let wire = readWire(at: candidate.url, calendar: calendar)
            else { continue }
            if candidate.modifiedAt >= usageStart {
                for (hour, tokens) in wire.usageByHour where hour >= usageStart && hour <= now {
                    hourly[hour] = hourly[hour].map { KimiSessionTokenUsage.sumTokens($0, tokens) } ?? tokens
                }
            }
            if let completion = wire.completion, completion.date >= completionCutoff, completion.date <= now {
                result.completedPrompts.insert("\(candidate.id):\(completion.id)")
            }
            let running = wire.turnStart.map { start in lock.map { start >= $0.startedAt } ?? false } ?? false
            guard hasRoom || running, let lastTurnAt = wire.lastTurnAt else { continue }
            let metadata = readMetadata(at: candidate.folder.appendingPathComponent("state.json"))
            guard running || metadata?.archived != true else { continue }
            let title = metadata?.title?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let contextWindow: ThreadContextUsage?
            if let used = wire.contextTokens, let alias = wire.modelAlias, let capacity = capacities[alias] {
                contextWindow = ThreadContextUsage(used: used, capacity: capacity)
            } else {
                contextWindow = nil
            }
            let state: ThreadExecutionState = running ? .running : (wire.state == .running ? .interrupted : wire.state)
            result.sessions.append(KimiSession(
                id: candidate.id, title: title?.isEmpty == false ? title : nil, model: wire.model,
                updatedAt: lastTurnAt, state: state, reasoningEffort: wire.reasoningEffort,
                contextWindow: contextWindow, tokenUsage: wire.tokenUsage
            ))
        }
        let present = Set(candidates.map(\.url))
        wires = wires.filter { present.contains($0.key) }
        let presentStateFiles = Set(candidates.map { $0.folder.appendingPathComponent("state.json") })
        cachedMetadata = cachedMetadata.filter { presentStateFiles.contains($0.key) }
        result.usage = Self.localUsage(hourly: hourly, today: today, includeHistory: includeHistory, calendar: calendar)
        return result
    }

    private struct SessionFile {
        let id: String
        let url: URL
        let folder: URL
        let modifiedAt: Date
    }

    private func sessionFiles() -> [SessionFile] {
        let sessions = dataDirectory.appendingPathComponent("sessions", isDirectory: true)
        var files: [SessionFile] = []
        for workspace in directoryContents(sessions) {
            for folder in directoryContents(workspace) {
                let wire = folder.appendingPathComponent("agents/main/wire.jsonl")
                guard let values = try? wire.resourceValues(forKeys: [.contentModificationDateKey]),
                      let modifiedAt = values.contentModificationDate else { continue }
                files.append(SessionFile(id: folder.lastPathComponent, url: wire, folder: folder, modifiedAt: modifiedAt))
            }
        }
        return files.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
            return lhs.id < rhs.id
        }
    }

    private func activeLocks() -> [String: Lock] {
        let folder = dataDirectory.appendingPathComponent("locks/sessions", isDirectory: true)
        let files = directoryContents(folder).filter { $0.pathExtension == "lock" }
        guard !files.isEmpty, let hostname = Self.localHostname() else { return [:] }
        var result: [String: Lock] = [:]
        for file in files {
            guard let lock = decode(Lock.self, at: file), lock.hostname == hostname,
                  let processStart = Self.processStartMilliseconds(lock.pid),
                  processStart <= lock.startedAt else { continue }
            result[file.deletingPathExtension().lastPathComponent] = lock
        }
        return result
    }

    private static func localUsage(
        hourly: [Date: Int64], today: Date, includeHistory: Bool, calendar: Calendar
    ) -> KimiLocalUsage {
        var daily: [Date: Int64] = [:]
        for (hour, tokens) in hourly {
            let day = calendar.startOfDay(for: hour)
            daily[day] = daily[day].map { KimiSessionTokenUsage.sumTokens($0, tokens) } ?? tokens
        }
        var result = KimiLocalUsage(todayTokens: daily[today], todayDayStart: today)
        guard includeHistory else { return result }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        result.daily = daily.map { day, tokens in
            DailyUsageBucket(startDate: formatter.string(from: day), tokens: tokens)
        }.sorted { $0.startDate < $1.startDate }
        result.hourly = hourly.map { hour, tokens in
            HourlyUsageBucket(hourStart: hour, tokens: tokens)
        }.sorted { $0.hourStart < $1.hourStart }
        return result
    }

    private func directoryContents(_ url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                       options: .skipsHiddenFiles)) ?? []
    }

    private func decode<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    private func readMetadata(at url: URL) -> Metadata? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let modifiedAt = attributes[.modificationDate] as? Date else {
            cachedMetadata.removeValue(forKey: url)
            return nil
        }
        if let entry = cachedMetadata[url],
           entry.fileNumber == fileNumber, entry.size == size, entry.modifiedAt == modifiedAt {
            return entry.metadata
        }
        let metadata = decode(Metadata.self, at: url)
        cachedMetadata[url] = CachedMetadata(
            fileNumber: fileNumber, size: size, modifiedAt: modifiedAt, metadata: metadata
        )
        return metadata
    }

    private func modelContextCapacities() -> [String: Int64] {
        let config = dataDirectory.appendingPathComponent("config.toml")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: config.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let modifiedAt = attributes[.modificationDate] as? Date else {
            cachedConfig = nil
            return [:]
        }
        if let cachedConfig,
           cachedConfig.fileNumber == fileNumber,
           cachedConfig.size == size,
           cachedConfig.modifiedAt == modifiedAt {
            return cachedConfig.capacities
        }
        guard let contents = try? String(contentsOf: config, encoding: .utf8) else { return [:] }
        var capacities: [String: Int64] = [:]
        var alias: String?
        // Extract the model tables written by Kimi. Other configuration fields
        // do not participate in the capacity lookup.
        let table = #/^\s*\[\s*models\s*\.\s*(?:"([^"\\]+)"|'([^']+)'|([A-Za-z0-9_-]+))\s*\]\s*(?:#.*)?$/#
        let sizePattern = #/^\s*max_context_size\s*=\s*([0-9](?:_?[0-9])*)\s*(?:#.*)?$/#
        for line in contents.split(whereSeparator: \.isNewline) {
            if let match = line.wholeMatch(of: table) {
                alias = (match.1 ?? match.2 ?? match.3).map { String($0) }
            } else if line.drop(while: \.isWhitespace).first == "[" {
                alias = nil
            } else if let alias, let match = line.wholeMatch(of: sizePattern),
                      let capacity = Int64(match.1.filter { $0 != "_" }), capacity > 0 {
                capacities[alias] = capacity
            }
        }
        cachedConfig = CachedConfig(
            fileNumber: fileNumber, size: size, modifiedAt: modifiedAt, capacities: capacities
        )
        return capacities
    }

    private func readWire(at url: URL, calendar: Calendar) -> Wire? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let modifiedAt = attributes[.modificationDate] as? Date else { return nil }
        var wire = wires[url] ?? Wire(fileNumber: fileNumber)
        if wire.fileNumber != fileNumber || size < wire.size || (size == wire.size && modifiedAt != wire.modifiedAt) {
            wire = Wire(fileNumber: fileNumber)
        }
        guard size != wire.size || modifiedAt != wire.modifiedAt else { return wire }
        do {
            wire.offset = try CodexRolloutLineReader.scanCommittedLines(
                url: url, from: wire.offset, to: size, oversizedKinds: [.kimiTurnPrompt, .kimiProfileBinding]
            ) { line, _, _ in
                if let line, let event = try? decoder.decode(Event.self, from: line) {
                    wire.consume(event, calendar: calendar)
                }
                return false
            }
        } catch { return nil }
        wire.size = size
        wire.modifiedAt = modifiedAt
        wires[url] = wire
        return wire
    }

    private static func localHostname() -> String? {
        // Read the same kernel hostname as Kimi's Node runtime. Foundation's
        // ProcessInfo.hostName can perform DNS lookups and prompt for network access.
        var bytes = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN))
        guard gethostname(&bytes, bytes.count) == 0, bytes.first != 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func processStartMilliseconds(_ pid: pid_t) -> Int64? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_status != UInt32(SZOMB) else { return nil }
        return Int64(info.pbi_start_tvsec) * 1000 + Int64(info.pbi_start_tvusec) / 1000
    }
}
