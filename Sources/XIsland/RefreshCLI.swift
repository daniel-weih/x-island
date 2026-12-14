import Darwin
import Foundation

struct RefreshModelOption: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String

    static func codex(_ model: CodexModelConfiguration.CatalogModel) -> Self {
        Self(id: model.id, displayName: model.displayName)
    }
}

/// A single CLI invocation site for both the picker and the model refresh.
struct RefreshCLI {
    typealias Failure = CodexRefreshInference.Failure
    let provider: IslandQuotaProvider
    let launch: CodexExecutableLocator.LaunchConfiguration
    let directory: URL

    init(_ provider: IslandQuotaProvider, launch: CodexExecutableLocator.LaunchConfiguration? = nil) throws {
        guard let launch = launch ?? Self.locate(provider) else { throw Failure.unavailable(provider) }
        self.provider = provider
        self.launch = launch
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("island-refresh-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func locate(_ provider: IslandQuotaProvider) -> CodexExecutableLocator.LaunchConfiguration? {
        if provider == .codex { return CodexExecutableLocator.locate() }
        func executable(_ environment: [String: String]) -> URL? {
            provider == .kimi ? KimiQuotaReader.locateExecutable(environment: environment)
                              : AgyUsageReader.locateExecutable(environment: environment)
        }
        var environment = ProcessInfo.processInfo.environment
        if executable(environment) == nil {
            let path = CodexExecutableLocator.resolveLoginShellPATH(environment: environment)
            environment = CodexExecutableLocator.mergingPATH(path, into: environment)
        }
        guard let url = executable(environment) else { return nil }
        return .init(executableURL: url, environment: CodexExecutableLocator.augmentedEnvironment(environment: environment))
    }

    static func models(for provider: IslandQuotaProvider) async throws -> [RefreshModelOption] {
        try Task.checkCancellation()
        if provider == .codex {
            return try await CodexConfigurationRefresh.listModels().map(RefreshModelOption.codex)
        }
        let cli = try Self(provider)
        defer { cli.cleanUp() }
        return try await cli.availableModels()
    }

    func availableModels() async throws -> [RefreshModelOption] {
        switch provider {
        case .codex:
            return try await Self.models(for: .codex)
        case .antigravity:
            // Legacy agy treats unknown positional commands as paid prompts.
            let help = try await execute(["--help"], timeout: 5, includeError: true)
            let text = String(decoding: help, as: UTF8.self)
            guard let start = text.range(of: "Available subcommands:"),
                  text[start.upperBound...].split(whereSeparator: \.isNewline)
                    .contains(where: { $0.split(whereSeparator: \.isWhitespace).first == "models" })
            else { throw Failure.unavailable(provider) }
            return try Self.parseModels(try await execute(["models"], timeout: 20), for: provider)
        case .kimi:
            return try Self.parseModels(try await execute(["provider", "list", "--json"], timeout: 15), for: provider)
        }
    }

    static func parseModels(_ data: Data, for provider: IslandQuotaProvider) throws -> [RefreshModelOption] {
        let models: [RefreshModelOption]
        switch provider {
        case .codex:
            throw Failure.unavailable(provider)
        case .antigravity:
            models = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line in
                let parts = line.split(separator: "\t", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                return RefreshModelOption(id: String(parts[0]), displayName: String(parts[1]))
            }
        case .kimi:
            // Provider configuration can contain credentials. Decode only model aliases and titles.
            struct Catalog: Decodable {
                struct Model: Decodable { let displayName: String? }
                let models: [String: Model]
            }
            guard let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else {
                throw Failure.unavailable(provider)
            }
            models = catalog.models.map { RefreshModelOption(id: $0.key, displayName: $0.value.displayName ?? $0.key) }
                .sorted { $0.id < $1.id }
        }
        var seen = Set<String>()
        let valid = models.filter {
            RefreshTarget(provider: provider, model: $0.id).isValid && !$0.displayName.isEmpty &&
                $0.displayName.utf8.count <= 256 && $0.displayName.rangeOfCharacter(from: .controlCharacters) == nil &&
                seen.insert($0.id).inserted
        }
        guard !valid.isEmpty else { throw Failure.unavailable(provider) }
        return valid
    }

    // Keep stdout in a bounded, nonblocking pipe. Never log CLI output or write provider data to disk.
    func execute(_ arguments: [String], timeout: Int = 180, input: FileHandle = .nullDevice,
                 includeError: Bool = false) async throws -> Data {
        let pipe = Pipe()
        let reader = pipe.fileHandleForReading
        let writer = pipe.fileHandleForWriting
        defer { try? reader.close(); try? writer.close() }
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw Failure.unavailable(provider) }
        let process = Process()
        process.executableURL = launch.executableURL
        process.environment = launch.environment
        process.currentDirectoryURL = directory
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = pipe
        process.standardError = includeError ? writer : FileHandle.nullDevice
        try Task.checkCancellation()
        do { try IslandChildProcesses.shared.launch(process) }
        catch { throw Failure.unavailable(provider) }
        defer { IslandChildProcesses.shared.didExit(process) }
        try? writer.close()
        let deadline = ContinuousClock.now + .seconds(timeout)
        var bytes = [UInt8](repeating: 0, count: 16_384)
        var output = Data()
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count > 0 {
                guard output.count + count <= 2_000_000 else { throw Failure.tooLarge }
                output.append(bytes, count: count)
                continue
            }
            if count < 0 {
                if errno == EINTR { continue }
                guard errno == EAGAIN else { throw Failure.unavailable(provider) }
            }
            if !process.isRunning {
                guard process.terminationStatus == 0 else { throw Failure.unavailable(provider) }
                // A launcher may exit while a child still holds stdout. Only EOF ends the stream.
                if count == 0 { return output }
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}
