import Foundation

enum IslandIdentity {
    static let name = "x-island"
    static let bundleIdentifier = "com.xisland.app"
    static let preferencePrefix = "xIsland."
}

extension Bundle {
    var isOnReadOnlyVolume: Bool {
        let url = bundleURL.resolvingSymlinksInPath()
        return (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
    }
}

/// The predecessor had different spellings for its app, storage, and identifiers.
enum PreviousIslandIdentity {
    private static let nameParts = ["Codex", "Island"]
    static let displayName = nameParts.joined(separator: " ")
    static let storageName = nameParts.joined()
    static let slug = nameParts.joined(separator: "-").lowercased()
    static let bundleIdentifier = "com.\(storageName.lowercased()).app"
    static let preferencePrefix = nameParts[0].lowercased() + nameParts[1] + "."
}
