import Foundation

/// Each CLI must report its own growth before it can sustain the shared trail.
struct TokenConsumptionActivity {
    struct Sample: Equatable {
        let dayStart: Date
        let tokens: Int64
        let isRunning: Bool
    }

    enum Playback: Equatable {
        case stopped
        case running
        case until(ContinuousClock.Instant)
    }

    private struct Source {
        let dayStart: Date
        var highWater: Int64?
        var playback = Playback.stopped

        mutating func observe(_ sample: Sample, now: ContinuousClock.Instant) {
            if CodexDisplayPolicy.shouldAnimateTokenConsumption(previous: highWater, current: sample.tokens) {
                // The last usage record can arrive after the turn has finished.
                playback = sample.isRunning ? .running : .until(now.advanced(by: .milliseconds(1600)))
            } else if let highWater, sample.tokens < highWater {
                playback = .stopped
            } else if playback == .running && !sample.isRunning {
                playback = .stopped
            } else if sample.isRunning, case .until(let deadline) = playback, deadline > now {
                // Usage and running state can be reported by separate polls.
                playback = .running
            }
            highWater = CodexDisplayPolicy.updatedTokenConsumptionHighWater(previous: highWater, current: sample.tokens)
        }
    }

    private var sources: [IslandQuotaProvider: Source] = [:]

    mutating func update(_ samples: [IslandQuotaProvider: Sample], now: ContinuousClock.Instant = .now) {
        // Removing a CLI or changing days discards its baseline and any pending pulse.
        sources = sources.filter { samples[$0.key]?.dayStart == $0.value.dayStart }
        for (provider, sample) in samples {
            sources[provider, default: Source(dayStart: sample.dayStart)].observe(sample, now: now)
        }
    }

    func playback(at now: ContinuousClock.Instant = .now) -> Playback {
        var latest = now
        for source in sources.values {
            switch source.playback {
            case .running: return .running
            case .until(let deadline): latest = max(latest, deadline)
            case .stopped: break
            }
        }
        return latest > now ? .until(latest) : .stopped
    }
}
