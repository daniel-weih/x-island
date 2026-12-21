import Foundation

enum SessionTokenUsage: Equatable {
    case codex(ThreadTokenUsage)
    case agy(AgyTokenCounts)
    case kimi(KimiSessionTokenUsage)

    var totalTokens: Int64? {
        switch self {
        case .codex(let usage): return usage.totalTokens
        case .agy(let counts): return counts.totalTokens
        case .kimi(let usage): return usage.totalTokens
        }
    }
}

extension DashboardConversation {
    var sessionTokens: SessionTokenUsage? {
        switch self {
        case .codex(let thread): return thread.tokenUsage.map(SessionTokenUsage.codex)
        case .agy(_, let details, _): return details?.reportedCounts.map(SessionTokenUsage.agy)
        case .kimi(let session): return session.tokenUsage.map(SessionTokenUsage.kimi)
        }
    }

    func tokenPopover(at rank: Int) -> IslandPopoverContent? {
        sessionTokens.map { .token(id: id, rank: rank, usage: $0) }
    }

    func contextPopover(at rank: Int) -> IslandPopoverContent {
        switch self {
        case .codex(let thread):
            return .context(id: id, rank: rank, usage: thread.tokenUsage?.contextWindow, showsLastCall: false)
        case .agy(_, let details, _):
            return .context(id: id, rank: rank, usage: details?.contextWindow, showsLastCall: true)
        case .kimi(let session):
            return .context(id: id, rank: rank, usage: session.contextWindow, showsLastCall: false)
        }
    }
}

enum IslandPopoverContent: Equatable {
    case token(id: String, rank: Int, usage: SessionTokenUsage)
    case context(id: String, rank: Int, usage: ThreadContextUsage?, showsLastCall: Bool)
    case reset(ResetCreditSummary)

    var identity: String {
        switch self {
        case .token(let id, let rank, _): return "token-\(rank)-\(id)"
        case .context(let id, let rank, _, _): return "context-\(rank)-\(id)"
        case .reset: return "reset"
        }
    }

    /// Keep a stationary pointer on the same session, never on a replacement row.
    func resolved(in conversations: [DashboardConversation], resetCredits: ResetCreditSummary?) -> Self? {
        switch self {
        case .token(let id, let rank, _), .context(let id, let rank, _, _):
            guard conversations.indices.contains(rank), conversations[rank].id == id else { return nil }
            if case .token = self { return conversations[rank].tokenPopover(at: rank) }
            return conversations[rank].contextPopover(at: rank)
        case .reset:
            guard let resetCredits, resetCredits.availableCount > 0 else { return nil }
            return .reset(resetCredits)
        }
    }
}
