import Foundation

enum IslandPopoverContent: Equatable {
    case token(threadID: String, rank: Int, usage: ThreadTokenUsage)
    case context(threadID: String, rank: Int, usage: ThreadTokenUsage?)
    case sessionContext(id: String, rank: Int, usage: ThreadContextUsage?, showsLastCall: Bool)
    case reset(ResetCreditSummary)

    var identity: String {
        switch self {
        case .token(let threadID, _, _): return "token-\(threadID)"
        case .context(let threadID, _, _): return "context-\(threadID)"
        case .sessionContext(let id, _, _, _): return "context-\(id)"
        case .reset: return "reset"
        }
    }

    /// Mouse movement selects the anchor; refreshes supply the displayed values.
    /// A moved/removed row must dismiss its tooltip instead of attaching old
    /// thread data to whichever row now occupies the pointer position.
    func resolved(
        in snapshot: CodexSnapshot,
        dashboardThreads: [ThreadSummary?]? = nil,
        sessionAtRank: (Int) -> (id: String, usage: ThreadContextUsage?)? = { _ in nil }
    ) -> IslandPopoverContent? {
        switch self {
        case .token(let threadID, let rank, _), .context(let threadID, let rank, _):
            let threads = dashboardThreads ?? CodexDisplayPolicy.visibleRecentThreads(from: snapshot.recentThreads).map(Optional.some)
            guard threads.indices.contains(rank), let thread = threads[rank], thread.id == threadID else { return nil }
            let usage = thread.tokenUsage
            if case .token = self {
                guard let usage else { return nil }
                return .token(threadID: threadID, rank: rank, usage: usage)
            }
            return .context(threadID: threadID, rank: rank, usage: usage)
        case .sessionContext(let id, let rank, _, let showsLastCall):
            guard let session = sessionAtRank(rank), session.id == id else { return nil }
            return .sessionContext(id: id, rank: rank, usage: session.usage, showsLastCall: showsLastCall)
        case .reset:
            guard let summary = snapshot.resetCredits, summary.availableCount > 0 else { return nil }
            return .reset(summary)
        }
    }
}
