import Darwin
import Foundation

enum KimiQuotaError: Error {
    case executableNotFound
    case unavailable
}

struct KimiQuotaWindow: Equatable, Identifiable, Sendable {
    enum ID: String, CaseIterable, CodingKey, Sendable {
        // Match the weekly and 5-hour columns used by Codex and Gemini.
        case limit7d, limit5h, monthTotal, monthCode
    }

    let id: ID
    let remainingFraction: Double
    let resetsAt: Date?

    static func inDisplayOrder(_ windows: [Self]) -> [Self] {
        ID.allCases.compactMap { id in windows.first { $0.id == id } }
    }
}

struct KimiQuotaSnapshot: Sendable {
    let windows: [KimiQuotaWindow]
    let plan: String?
}

enum KimiQuotaReader {
    static func locateExecutable(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        let environment = CodexExecutableLocator.augmentedEnvironment(environment: environment)
        let searchPaths = (environment["PATH"] ?? "").split(separator: ":")
            .filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: String($0), isDirectory: true) }
        let directories = [home.appendingPathComponent(".kimi-code/bin", isDirectory: true)] + searchPaths
        return directories.lazy.map({ $0.appendingPathComponent("kimi") })
            .first(where: CodexExecutableLocator.isExecutableFile(at:))
    }

    static func readSnapshot(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async throws -> KimiQuotaSnapshot {
        guard let executable = locateExecutable(environment: environment, home: home) else {
            throw KimiQuotaError.executableNotFound
        }
        let environment = CodexExecutableLocator.augmentedEnvironment(environment: environment)
        let manager = FileManager.default

        try Task.checkCancellation()
        let workspace = manager.temporaryDirectory
            .appendingPathComponent("x-island-kimi-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: workspace, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: workspace) }

        let output = Pipe()
        let input = output.fileHandleForReading
        let writer = output.fileHandleForWriting
        let descriptor = input.fileDescriptor
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1 else {
            try? input.close()
            try? writer.close()
            throw KimiQuotaError.unavailable
        }
        defer {
            try? input.close()
            try? writer.close()
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = ["web", "--json", "--no-open", "--host", "127.0.0.1", "--port", "0"]
        process.currentDirectoryURL = workspace
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { IslandChildProcesses.shared.didExit($0) }
        try IslandChildProcesses.shared.launch(process)
        // Close the parent's write end immediately so an early child exit delivers EOF.
        try? writer.close()
        defer { IslandChildProcesses.shared.terminate(process) }

        let ready = try await readReady(from: descriptor, process: process)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForResource = 10
        let session = URLSession(configuration: configuration, delegate: LoopbackDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        async let plan = readPlan(session: session, ready: ready)
        let usage = try await fetch(.usage, session: session, ready: ready, timeout: 10)
        let windows = try decodeWindows(usage)
        return KimiQuotaSnapshot(windows: windows, plan: await plan)
    }

    private static func readPlan(session: URLSession, ready: ServerReady) async -> String? {
        guard let profile = try? await fetch(.userinfo, session: session, ready: ready, timeout: 4) else { return nil }
        return decodePlan(profile)
    }

    private enum Endpoint: String {
        case usage, userinfo
    }

    private static func fetch(
        _ endpoint: Endpoint, session: URLSession, ready: ServerReady, timeout: TimeInterval
    ) async throws -> Data {
        let url = try ready.url(for: endpoint)
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("Bearer " + ready.token, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw KimiQuotaError.unavailable }
        return data
    }

    private static func readReady(from descriptor: Int32, process: Process) async throws -> ServerReady {
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        var buffer = [UInt8](repeating: 0, count: 4096)
        var output = Data()
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                output.append(contentsOf: buffer.prefix(count))
                guard output.count <= 16_384 else { break }
                if let end = output.firstIndex(of: 10) {
                    return try JSONDecoder().decode(ServerReady.self, from: output[..<end])
                }
            } else if count < 0, errno == EAGAIN || errno == EINTR {
                if errno == EAGAIN && !process.isRunning { break }
                try await Task.sleep(for: .milliseconds(25))
            } else {
                break
            }
        }
        throw KimiQuotaError.unavailable
    }

    static func decodeWindows(_ data: Data) throws -> [KimiQuotaWindow] {
        let response = try JSONDecoder().decode(UsageResponse.self, from: data)
        guard response.code == 0, response.data.kind == "ok", let usages = response.data.quota?.usages else {
            throw KimiQuotaError.unavailable
        }
        return usages.windows
    }

    static func decodePlan(_ data: Data) -> String? {
        guard let response = try? JSONDecoder().decode(ProfileResponse.self, from: data),
              response.code == 0, response.data.kind == "ok",
              let plan = response.data.userInfo?.userLevelName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !plan.isEmpty else { return nil }
        return plan
    }

    private struct ServerReady: Decodable {
        let origin: URL
        let token: String

        func url(for endpoint: Endpoint) throws -> URL {
            guard !token.isEmpty, origin.scheme == "http", origin.host == "127.0.0.1",
                  let port = origin.port, (1...65_535).contains(port),
                  origin.user == nil, origin.password == nil,
                  origin.path.isEmpty || origin.path == "/", origin.query == nil, origin.fragment == nil else {
                throw KimiQuotaError.unavailable
            }
            return origin.appendingPathComponent("api/v1/oauth/\(endpoint.rawValue)")
        }
    }

    private struct ProfileResponse: Decodable {
        struct Result: Decodable {
            struct Account: Decodable {
                let userLevelName: String?
            }

            let kind: String
            let userInfo: Account?
        }

        let code: Int
        let data: Result
    }

    private struct UsageResponse: Decodable {
        struct Result: Decodable {
            let kind: String
            let quota: Quota?
        }

        struct Quota: Decodable {
            let usages: Usages
        }

        struct Usages: Decodable {
            let windows: [KimiQuotaWindow]

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: KimiQuotaWindow.ID.self)
                windows = KimiQuotaWindow.ID.allCases.compactMap { id in
                    guard let report = try? container.decode(Window.self, forKey: id),
                          (0...1).contains(report.usedRatio) else { return nil }
                    let resetsAt = report.resetAt.flatMap { value in
                        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
                            ?? (try? Date.ISO8601FormatStyle().parse(value))
                    }
                    return KimiQuotaWindow(id: id, remainingFraction: 1 - report.usedRatio, resetsAt: resetsAt)
                }
            }

            private struct Window: Decodable {
                let usedRatio: Double
                let resetAt: String?
            }
        }

        let code: Int
        let data: Result
    }

    private final class LoopbackDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}

enum IslandQuotaAvailability {
    static func detect(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Set<IslandQuotaProvider> {
        var available: Set<IslandQuotaProvider> = []
        if CodexExecutableLocator.locateWithoutLoginShell(environment: environment) != nil {
            available.insert(.codex)
        }
        if AgyUsageReader.locateExecutable(environment: environment) != nil {
            available.insert(.antigravity)
        }
        if KimiQuotaReader.locateExecutable(environment: environment, home: home) != nil {
            available.insert(.kimi)
        }
        return available
    }
}
