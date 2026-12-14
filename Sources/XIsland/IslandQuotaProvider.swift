enum IslandQuotaProvider: String, CaseIterable, Codable, Sendable {
    case codex, antigravity, kimi

    var label: String {
        switch self {
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .kimi: return "Kimi Code"
        }
    }
}
