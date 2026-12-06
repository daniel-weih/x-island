import Darwin
import Foundation

enum IslandDataMigration {
    private static let configurationName = "CodexConfiguration.json"
    private static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    static func configurationURL(in support: URL = applicationSupport) -> URL {
        support.appendingPathComponent(IslandIdentity.name, isDirectory: true)
            .appendingPathComponent(configurationName)
    }

    static func configurationURLForLaunch(in support: URL = applicationSupport, allowMigration: Bool) -> URL {
        let manager = FileManager.default
        let current = configurationURL(in: support)
        let previousDirectory = support.appendingPathComponent(PreviousIslandIdentity.storageName, isDirectory: true)
        let previous = previousDirectory.appendingPathComponent(configurationName)
        guard !manager.fileExists(atPath: current.path),
              let directory = try? previousDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              directory.isDirectory == true, directory.isSymbolicLink != true,
              let file = try? previous.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              file.isRegularFile == true, file.isSymbolicLink != true else { return current }
        guard allowMigration else { return previous }
        do {
            try manager.createDirectory(at: current.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.moveItem(at: previous, to: current)
            _ = rmdir(previousDirectory.path)
        } catch {
            // Use the previous configuration for this launch if it could not be moved.
            if !manager.fileExists(atPath: current.path) { return previous }
        }
        return current
    }

    static func migratePreferences(defaults: UserDefaults = .standard,
                                   previousDomain: String = PreviousIslandIdentity.bundleIdentifier,
                                   currentDomain: String = IslandIdentity.bundleIdentifier) {
        var current = defaults.persistentDomain(forName: currentDomain) ?? [:]
        let previous = previousDomain == currentDomain ? [:] : (defaults.persistentDomain(forName: previousDomain) ?? [:])
        let previousPrefix = PreviousIslandIdentity.preferencePrefix
        let previousValues = current.merging(previous) { current, _ in current }
            .filter { $0.key.hasPrefix(previousPrefix) }
        guard !previousValues.isEmpty || !previous.isEmpty else { return }
        for (key, value) in previousValues {
            current.removeValue(forKey: key)
            let newKey = IslandIdentity.preferencePrefix + String(key.dropFirst(previousPrefix.count))
            if current[newKey] == nil { current[newKey] = value }
        }
        defaults.setPersistentDomain(current, forName: currentDomain)
        if !previous.isEmpty, defaults.synchronize() {
            defaults.removePersistentDomain(forName: previousDomain)
            _ = defaults.synchronize()
        }
    }
}
