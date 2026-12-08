import CryptoKit
import Darwin
import Foundation
import notify

enum AgyActivity {
    private static let pluginName = "x-island-activity"
    private static let previousPluginName = "\(PreviousIslandIdentity.slug)-activity"
    static let installedExecutablePath = "/Applications/x-island.app/Contents/MacOS/x-island"
    static let completionNotificationName = "com.xisland.app.agyTurnCompleted"
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/x-island/agy-activity", isDirectory: true)

    static func upgradeInstalledPlugin(from bundledPlugin: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let manager = FileManager.default
        let plugins = home.appendingPathComponent(".gemini/config/plugins", isDirectory: true)
        let previous = plugins.appendingPathComponent(previousPluginName, isDirectory: true)
        let current = plugins.appendingPathComponent(pluginName, isDirectory: true)
        guard !manager.fileExists(atPath: current.path),
              let folder = try? previous.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              folder.isDirectory == true, folder.isSymbolicLink != true,
              var installed = pluginObject(at: previous.appendingPathComponent("plugin.json")),
              installed["name"] as? String == previousPluginName,
              let bundled = pluginObject(at: bundledPlugin.appendingPathComponent("plugin.json")),
              bundled["name"] as? String == pluginName,
              var hooks = pluginObject(at: previous.appendingPathComponent("hooks.json")),
              hooks[pluginName] == nil,
              var events = hooks.removeValue(forKey: previousPluginName) as? [String: Any] else { return }

        let previousDisplayName = PreviousIslandIdentity.displayName
        let previousExecutable = "/Applications/\(previousDisplayName).app/Contents/MacOS/\(previousDisplayName)"
        let previousCopy = [
            "displayName": "\(previousDisplayName) Activity",
            "description": "Shows local Antigravity CLI activity in \(previousDisplayName)."
        ]
        installed["name"] = pluginName
        for (field, original) in previousCopy {
            if installed[field] as? String == original, let updated = bundled[field] as? String {
                installed[field] = updated
            }
        }
        for (event, value) in events {
            guard var handlers = value as? [[String: Any]] else { continue }
            for index in handlers.indices {
                if let command = handlers[index]["command"] as? String {
                    handlers[index]["command"] = command.replacingOccurrences(of: previousExecutable, with: installedExecutablePath)
                }
            }
            events[event] = handlers
        }
        hooks[pluginName] = events

        let staging = plugins.appendingPathComponent(".x-island-activity-update-\(UUID().uuidString)", isDirectory: true)
        let candidate = staging.appendingPathComponent("candidate")
        let backup = staging.appendingPathComponent("previous")
        do {
            try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var keepBackup = false
            defer { if !keepBackup { try? manager.removeItem(at: staging) } }
            try manager.copyItem(at: previous, to: candidate)
            for (name, object) in [("plugin.json", installed), ("hooks.json", hooks)] {
                let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
                try data.write(to: candidate.appendingPathComponent(name), options: .atomic)
            }
            try manager.moveItem(at: previous, to: backup)
            do {
                try manager.moveItem(at: candidate, to: current)
            } catch {
                do { try manager.moveItem(at: backup, to: previous) }
                catch { keepBackup = true }
            }
        } catch {
            // Optional AGY integration can retry on the next launch.
        }
    }

    private static func pluginObject(at url: URL) -> [String: Any]? {
        guard let file = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              file.isRegularFile == true, file.isSymbolicLink != true, let size = file.fileSize, size <= 8192,
              let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    struct Session: Equatable, Identifiable, Sendable {
        let id: String
        let conversationID: UUID?
        let model: String?
        var updatedAt: Date? = nil
    }

    private struct Metadata: Codable {
        let conversationID: UUID
        let model: String?
    }

    private struct HookEvent: Decodable {
        enum Kind: String, Decodable {
            case preInvocation = "PreInvocation"
            case stop = "Stop"
        }

        let hookEventName: Kind
        let conversationId: UUID
        let modelName: String?
        let terminationReason: String?
        let fullyIdle: Bool?
    }

    static func recordHook() {
        // Both hooks accept an empty reply. Only persist the session ID and model.
        defer { print("{}") }
        guard let process = agyAncestor(),
              let data = try? FileHandle.standardInput.readToEnd(),
              recordHook(data, process: process, in: directory) else { return }
        // Darwin notify_post delivers synchronously to notifyd before this short-lived hook exits.
        _ = notify_post(completionNotificationName)
    }

    static func recordHook(_ data: Data, process: proc_bsdinfo, in directory: URL) -> Bool {
        guard let event = try? JSONDecoder().decode(HookEvent.self, from: data) else { return false }
        let conversation = sessionID(for: event.conversationId)
        let marker = directory.appendingPathComponent("\(processStamp(process)).\(conversation).active")
        switch event.hookEventName {
        case .preInvocation:
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                       attributes: [.posixPermissions: 0o700])
                let trimmedModel = event.modelName?.trimmingCharacters(in: .whitespacesAndNewlines)
                let model = trimmedModel.flatMap { $0.isEmpty ? nil : String($0.prefix(160)) }
                let metadata = Metadata(conversationID: event.conversationId, model: model)
                try JSONEncoder().encode(metadata).write(to: marker, options: .atomic)
            } catch {
                // Activity reporting is optional for AGY to complete its turn.
            }
            return false
        case .stop:
            let completed = event.terminationReason == "NO_TOOL_CALL"
            if completed, event.fullyIdle == false { return false }
            // The matching start marker lets one Stop claim the completion.
            return unlink(marker.path) == 0 && completed && event.fullyIdle == true
        }
    }

    static func sessionID(for conversationID: UUID) -> String {
        SHA256.hash(data: Data(conversationID.uuidString.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func isRunning(in directory: URL = directory) -> Bool {
        !activeSessions(in: directory).isEmpty
    }

    static func activeSessions(in directory: URL = directory) -> [Session] {
        let markers = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var sessions: [String: Session] = [:]
        for marker in markers.sorted() where marker.hasSuffix(".active") {
            let parts = marker.split(separator: ".")
            guard parts.count == 5, parts[3].count == 64, let pid = pid_t(parts[0]) else { continue }
            let url = directory.appendingPathComponent(marker)
            if let process = processInfo(pid), processStamp(process) == parts.prefix(3).joined(separator: ".") {
                let id = String(parts[3])
                let metadata = readMetadata(at: url)
                if metadata != nil || sessions[id] == nil {
                    // Previous app builds wrote empty markers. They still indicate an active session.
                    let updatedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    sessions[id] = Session(id: id, conversationID: metadata?.conversationID,
                                           model: metadata?.model, updatedAt: updatedAt)
                }
            } else {
                // A killed CLI may exit without running Stop. Also reject a reused PID.
                _ = unlink(url.path)
            }
        }
        return sessions.values.sorted { $0.id < $1.id }
    }

    private static func readMetadata(at url: URL) -> Metadata? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 2_048,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 2_048) else { return nil }
        return try? JSONDecoder().decode(Metadata.self, from: data)
    }

    private static func agyAncestor() -> proc_bsdinfo? {
        var pid = getppid()
        var name = [CChar](repeating: 0, count: Int(MAXCOMLEN) * 2)
        // Antigravity Apps can share the plugin registry. Only local CLI hooks count.
        for _ in 0..<16 {
            guard let process = processInfo(pid) else { return nil }
            if proc_name(pid, &name, UInt32(name.count)) > 0, String(cString: name) == "agy" {
                return process
            }
            pid = pid_t(process.pbi_ppid)
        }
        return nil
    }

    private static func processInfo(_ pid: pid_t) -> proc_bsdinfo? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_uid == getuid(), info.pbi_status != UInt32(SZOMB) else { return nil }
        return info
    }

    private static func processStamp(_ process: proc_bsdinfo) -> String {
        "\(process.pbi_pid).\(process.pbi_start_tvsec).\(process.pbi_start_tvusec)"
    }
}
