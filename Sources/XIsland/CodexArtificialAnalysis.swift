import Foundation
import CoreFoundation

/// Reads the public site's serialized page data without executing its JavaScript.
enum CodexArtificialAnalysis {
    static let modelsURL = URL(string: "https://artificialanalysis.ai/models")!
    // Not a valid effort slug. An empty answer means the model was uncertain.
    static let nonEffortLabel = "not_an_effort"

    struct ModelIssue: CustomStringConvertible {
        let model: String
        let message: String
        var versionMismatch = false

        var description: String { model + " · " + message }
    }

    struct Snapshot {
        let version: String
        var scores: [CodexModelConfiguration.AAScore]
        var issues: [ModelIssue] = []

        func requireComplete() throws {
            if !issues.isEmpty { throw ScoreError.modelIssues(issues) }
        }

        func applying(to previous: CodexModelConfiguration, at date: Date) throws -> CodexModelConfiguration {
            // A verified directory with no matching models is a successful empty result.
            // Every successfully parsed model contributes a row even when its score is null.
            if scores.isEmpty { try requireComplete() }
            if let cached = previous.aaIndexVersion, version.compare(cached, options: .numeric) == .orderedAscending,
               scores.isEmpty || issues.contains(where: \.versionMismatch) {
                throw ScoreError.unconfirmedRollback(from: cached, to: version)
            }

            let failedModels = Set(issues.map(\.model))
            let retained = (previous.aaScores ?? []).filter { $0.version == version && failedModels.contains($0.model) }
            var updated = previous
            updated.aaIndexVersion = version
            updated.aaScores = scores + retained
            updated.aaUpdatedAt = date
            return try CodexModelConfiguration.decode(JSONEncoder().encode(updated))
        }
    }

    struct Row {
        let model: String
        let source: URL
        let name: String
        let slug: String?
        let level: Int?
        let score: Double?

        func entry(_ effort: String, version: String) -> CodexModelConfiguration.AAScore {
            .init(model: model, effort: effort, score: score, version: version,
                  source: source.absoluteString, effortLevel: level)
        }
    }

    struct Evidence {
        var version: String
        var rows: [Row] = []
        var issues: [ModelIssue] = []
    }

    static func collect(_ models: [CodexModelConfiguration.CatalogModel],
                        load: (URL) async throws -> String) async throws -> Evidence {
        let catalogIDs = Set(models.map(\.id))
        let requestedModels = models + CodexModelConfiguration.antigravityModels.filter { !catalogIDs.contains($0.id) }
        let index: [[String: Any]]
        do {
            index = try pageObjects(try await load(modelsURL))
        } catch CodexConfigurationRefresh.RefreshError.invalidSource {
            throw ScoreError.unavailablePage
        } catch CodexConfigurationRefresh.RefreshError.invalidAA {
            throw ScoreError.unknownIndexVersion
        }
        let versions = indexVersions(in: index)
        guard let version = versions.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else {
            throw ScoreError.unknownIndexVersion
        }
        var rows: [Row] = []
        var issues: [ModelIssue] = []
        let releases: [String: URL]
        if let directory = releaseURLs(in: index, models: requestedModels) {
            releases = directory
        } else {
            // AA's initialModels is a selection of effort rows, not the full catalog.
            let featured = index.compactMap { $0["initialModels"] as? [[String: Any]] }.flatMap { $0 }
            let records = featured.compactMap { row -> [String: Any]? in
                guard var release = row["release"] as? [String: Any] else { return nil }
                release["creator"] = row["creator"]
                release["releaseDate"] = row["releaseDate"]
                return release
            }
            // If the landing page changes shape again, the public sitemap is independent.
            var directory = releaseURLs(in: records, models: requestedModels) ?? [:]
            let missing = requestedModels.filter { directory[$0.id] == nil }
            if !missing.isEmpty {
                do {
                    let sitemap = try await load(URL(string: "https://artificialanalysis.ai/sitemap.xml")!)
                    let slugs = try releaseSlugs(in: sitemap)
                    for model in missing {
                        let slug = model.id.replacingOccurrences(of: ".", with: "-")
                        if slugs.contains(slug) { directory[model.id] = modelsURL.appendingPathComponent(slug) }
                    }
                } catch {
                    try Task.checkCancellation()
                    guard !directory.isEmpty else { throw ScoreError.invalidDirectory }
                    // Retain same-version scores for models the partial list cannot resolve.
                    issues += missing.map { ModelIssue(model: $0.id, message: ScoreError.invalidDirectory.localizedDescription) }
                }
            }
            releases = directory
        }
        guard releases.count <= 40 else { throw ScoreError.invalidDirectory }
        for model in requestedModels {
            try Task.checkCancellation()
            guard let url = releases[model.id] else { continue }
            do {
                let page = try await load(url)
                let (pageVersion, entries) = try candidates(page, modelID: model.id, source: url)
                if pageVersion == version {
                    rows += entries
                } else {
                    issues.append(.init(model: model.id, message: "榜单 / Index " + version + " · 模型页 / Model page " + pageVersion,
                                        versionMismatch: true))
                }
            } catch {
                try Task.checkCancellation()
                let reason: String
                switch error {
                case CodexConfigurationRefresh.RefreshError.invalidSource: reason = ScoreError.unavailablePage.localizedDescription
                case CodexConfigurationRefresh.RefreshError.invalidAA: reason = ScoreError.invalidModelPage.localizedDescription
                default: reason = error.localizedDescription
                }
                issues.append(.init(model: model.id, message: reason))
            }
        }
        return Evidence(version: version, rows: rows, issues: issues)
    }

    private enum ScoreError: LocalizedError {
        case unknownIndexVersion, unavailablePage, invalidDirectory, invalidModelPage
        case modelIssues([ModelIssue]), unconfirmedRollback(from: String, to: String)

        var errorDescription: String? {
            switch self {
            case .unavailablePage: return "AA 网页响应异常 / Invalid AA response"
            case .unknownIndexVersion: return "无法确认 AA 榜单版本 / Unknown AA leaderboard version"
            case .invalidDirectory: return "AA 模型列表无法识别 / Unrecognized AA model directory"
            case .invalidModelPage: return "模型评分格式无法识别 / Unrecognized model score data"
            case .modelIssues(let issues): return issues.map(\.description).joined(separator: "\n")
            case .unconfirmedRollback(let from, let to): return "AA 版本回退待核实 / Unconfirmed AA rollback " + from + " → " + to
            }
        }
    }

    // Only canonical model links are candidates. The detail page verifies provider, release and index version.
    private static func releaseSlugs(in sitemap: String) throws -> Set<String> {
        guard !sitemap.contains("<!"), let document = try? XMLDocument(xmlString: sitemap, options: .nodeLoadExternalEntitiesNever),
              let root = document.rootElement(), root.name == "urlset" else { throw ScoreError.invalidDirectory }
        let prefix = modelsURL.absoluteString + "/"
        let slugs = Set(root.elements(forName: "url").compactMap { entry -> String? in
            guard let value = entry.elements(forName: "loc").first?.stringValue, value.hasPrefix(prefix) else { return nil }
            let slug = String(value.dropFirst(prefix.count))
            return CodexModelConfiguration.isID(slug) ? slug : nil
        })
        guard !slugs.isEmpty else { throw ScoreError.invalidDirectory }
        return slugs
    }

    private static func releaseURLs(in objects: [[String: Any]], models: [CodexModelConfiguration.CatalogModel]) -> [String: URL]? {
        let allowed = Set(models.map(\.id))
        var result: [String: URL] = [:]
        var listedModels = Set<String>()
        var hasRelease = false
        for object in objects {
            guard let creator = (object["creator"] as? [String: Any])?["slug"] as? String, !creator.isEmpty,
                  object["release"] == nil,
                  let name = object["name"] as? String, !name.isEmpty,
                  let slug = object["slug"] as? String, !slug.isEmpty else { continue }
            let id = name.lowercased().replacingOccurrences(of: " ", with: "-")
            // Exact release identity prevents matching a similarly named specialist variant.
            if ["openai", "google"].contains(creator), slug != id.replacingOccurrences(of: ".", with: "-") { continue }
            let matchesCatalog = allowed.contains(id) && creator == creatorSlug(for: id)
            if matchesCatalog { listedModels.insert(id) }
            guard let date = object["releaseDate"] as? String, !date.isEmpty else { continue }
            hasRelease = true
            if matchesCatalog {
                result[id] = modelsURL.appendingPathComponent(slug)
            }
        }
        // A named catalog model without a usable release record is not verified absence.
        guard hasRelease, listedModels.count == result.count else { return nil }
        return result
    }

    private static func creatorSlug(for modelID: String) -> String {
        CodexModelConfiguration.antigravityModels.contains { $0.id == modelID } ? "google" : "openai"
    }

    static func candidates(_ html: String, modelID: String, source: URL) throws -> (String, [Row]) {
        let objects = try pageObjects(html)
        // A release page has one unversioned intelligenceIndex per effort. Multiple
        // active definitions on that page cannot be safely associated with its scores.
        let versions = indexVersions(in: objects)
        guard versions.count == 1, let version = versions.first else { throw ScoreError.invalidModelPage }
        var result: [Row] = []
        for object in objects {
            guard (object["creator"] as? [String: Any])?["slug"] as? String == creatorSlug(for: modelID),
                  let release = object["release"] as? [String: Any], let releaseName = release["name"] as? String,
                  releaseName.lowercased().replacingOccurrences(of: " ", with: "-") == modelID,
                  release["slug"] as? String == modelID.replacingOccurrences(of: ".", with: "-"),
                  let name = object["name"] as? String,
                  let rawScore = object["intelligenceIndex"] ?? object["intelligence_index"] else { continue }
            let metadata = try parseEffort(object["effort"], name: name, releaseName: releaseName)
            let score: Double?
            if rawScore is NSNull { score = nil }
            else {
                guard let number = rawScore as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue.isFinite, (0...100).contains(number.doubleValue) else {
                    throw CodexConfigurationRefresh.RefreshError.invalidAA
                }
                score = number.doubleValue
            }
            result.append(Row(model: modelID, source: source, name: name, slug: metadata?.0,
                              level: metadata?.1, score: score))
        }
        guard !result.isEmpty else { throw CodexConfigurationRefresh.RefreshError.invalidAA }
        return (version, result)
    }

    // The model assigns each effort, but the actual score always comes from its source row.
    static func resolve(_ evidence: Evidence, choices: [Int: String],
                        catalog: [CodexModelConfiguration.CatalogModel]) -> Snapshot {
        var snapshot = Snapshot(version: evidence.version, scores: [], issues: evidence.issues)
        let groups = Dictionary(grouping: evidence.rows.indices, by: { evidence.rows[$0].model })
        for id in groups.keys.sorted() {
            let allowed = Set((catalog.first { $0.id == id }?.reasoningEfforts ?? [])
                .map(CodexModelConfiguration.AAScore.normalizedEffort))
            var scores: [String: CodexModelConfiguration.AAScore] = [:]
            var valid = true
            for index in groups[id] ?? [] {
                let row = evidence.rows[index]
                guard let choice = choices[index] else { valid = false; break }
                let effort = CodexModelConfiguration.AAScore.normalizedEffort(choice)
                if let slug = row.slug {
                    guard effort == slug else { valid = false; break }
                } else {
                    // An unfamiliar display label is usable only with corroborating catalog metadata.
                    func mentions(_ slug: String) -> Bool {
                        let pattern = #"(?<![a-z0-9.-])"# + NSRegularExpression.escapedPattern(for: slug) + #"(?![a-z0-9.-])"#
                        return row.name.lowercased().range(of: pattern, options: .regularExpression) != nil
                    }
                    if effort == nonEffortLabel {
                        let known = allowed.union(CodexModelConfiguration.AAScore.defaultLevels.keys).union(["non-reasoning"])
                        guard !known.contains(where: mentions) else { valid = false; break }
                        continue
                    }
                    guard allowed.contains(effort), CodexModelConfiguration.isID(effort),
                          mentions(effort) || (effort == "none" && mentions("non-reasoning")) else {
                        valid = false; break
                    }
                }
                if let previous = scores[effort] {
                    guard previous.score == row.score else { valid = false; break }
                    if row.level == nil { continue }
                    if let old = previous.effortLevel, old != row.level { valid = false; break }
                }
                scores[effort] = row.entry(effort, version: evidence.version)
            }
            if !valid || scores.isEmpty {
                snapshot.issues.append(.init(model: id, message: ScoreError.invalidModelPage.localizedDescription))
                continue
            }
            snapshot.scores += CodexModelConfiguration.AAScore.orderedEfforts(in: Array(scores.values)).compactMap { scores[$0] }
        }
        return snapshot
    }

    private static func parseEffort(_ raw: Any?, name: String, releaseName: String) throws -> (String, Int?)? {
        typealias AAScore = CodexModelConfiguration.AAScore
        let invalid = CodexConfigurationRefresh.RefreshError.invalidAA
        let metadata = raw as? [String: Any]
        guard raw == nil || metadata != nil else { throw invalid }
        var level: Int?
        if let value = metadata?["level"], !(value is NSNull) {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let integer = Int(exactly: number.doubleValue), integer >= 0 else { throw invalid }
            level = integer
        }
        if let value = metadata?["slug"] {
            // A malformed slug must not be silently replaced by the display name.
            guard let text = value as? String else { throw invalid }
            let slug = AAScore.normalizedEffort(text)
            guard CodexModelConfiguration.isID(slug) else { throw invalid }
            return (slug, level)
        }
        // Legacy pages provide only level and name. A bare parenthetical label
        // without effort metadata is not evidence of a new reasoning effort.
        let pattern = "^" + NSRegularExpression.escapedPattern(for: releaseName) + #" \(([A-Za-z0-9][A-Za-z0-9.-]*)\)$"#
        guard let suffix = CodexConfigurationRefresh.captures(pattern, name).first?.first else {
            if level != nil { throw invalid }
            return nil
        }
        let slug = AAScore.normalizedEffort(suffix)
        guard level != nil || AAScore.defaultLevels[slug] != nil else { return nil }
        return (slug, level)
    }

    private static func indexVersions(in objects: [[String: Any]]) -> Set<String> {
        Set(objects.compactMap { object in
            guard object["deprecated"] as? Bool != true,
                  let name = object["name"] as? String,
                  object["href"] as? String == "/evaluations/artificial-analysis-intelligence-index"
                    || object["slug"] as? String == "artificial-analysis-intelligence-index"
                    || object["shortName"] as? String == "Artificial Analysis Intelligence Index" else { return nil }
            return CodexConfigurationRefresh.captures(
                #"^Artificial Analysis Intelligence Index (v[0-9]+(?:\.[0-9]+)*)$"#, name
            ).first?.first
        })
    }

    private static func pageObjects(_ html: String) throws -> [[String: Any]] {
        guard html.utf8.count <= 8_000_000 else { throw CodexConfigurationRefresh.RefreshError.invalidAA }
        var stream = ""
        for match in CodexConfigurationRefresh.captures(#"(?s)self\.__next_f\.push\((\[.*?\])\)</script>"#, html) {
            guard let data = match[0].data(using: .utf8),
                  let chunk = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  chunk.count == 2, chunk[0] as? Int == 1, let payload = chunk[1] as? String else { continue }
            stream += payload
        }
        var objects: [[String: Any]] = []
        func visit(_ value: Any, depth: Int = 0) {
            guard depth < 100 else { return }
            if let object = value as? [String: Any] {
                objects.append(object)
                for child in object.values { visit(child, depth: depth + 1) }
            } else if let array = value as? [Any] {
                for child in array { visit(child, depth: depth + 1) }
            }
        }
        // Flight chunks can split JSON records; join first, then decode complete records.
        for line in stream.split(separator: "\n") {
            guard let separator = line.firstIndex(of: ":"),
                  let data = String(line[line.index(after: separator)...]).data(using: .utf8),
                  let value = try? JSONSerialization.jsonObject(with: data) else { continue }
            visit(value)
        }
        guard !objects.isEmpty else { throw CodexConfigurationRefresh.RefreshError.invalidAA }
        return objects
    }
}
