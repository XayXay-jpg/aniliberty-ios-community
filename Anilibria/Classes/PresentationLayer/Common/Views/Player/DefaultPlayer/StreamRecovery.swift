import Foundation

/// A moving playhead can hide a dead HLS connection until buffered segments run out.
struct StreamRecovery {
    private var available: Bool?
    private var changedAt: TimeInterval?
    private var lastGrowth: TimeInterval?
    private var bufferEnd: Double?
    private var retryAfter: TimeInterval = 0
    private var attempts = 0

    mutating func pathChanged(available: Bool, now: TimeInterval) {
        if self.available != nil {
            changedAt = now
            attempts = 0
            retryAfter = now + 1
        }
        self.available = available
    }

    mutating func resetBuffer() {
        lastGrowth = nil
        bufferEnd = nil
    }

    /// Return true only when a new connection is warranted. Progress on the
    /// existing connection cancels speculative work, even after a route change.
    mutating func shouldPrepare(now: TimeInterval, position: Double, duration: Double,
                                end: Double?, rate: Double, stalledFor: Double) -> Bool {
        guard available != false, position.isFinite, position >= 0,
              duration.isFinite, duration - position > 0.5 else { return false }
        if lastGrowth == nil { lastGrowth = now }
        if let end, end.isFinite, end >= position {
            if let previous = bufferEnd, end > previous + 0.05 {
                lastGrowth = now
                attempts = 0
                retryAfter = 0
            }
            bufferEnd = end
        }
        let ahead = max(0, (end ?? position) - position)
        guard (end ?? position) < duration - 0.25, attempts < 2, now >= retryAfter else { return false }
        let idle = now - (lastGrowth ?? now)
        let recentChange = changedAt.map { now - $0 <= 90 } ?? false
        // Some tunnels do not trigger NWPathMonitor. Be more conservative then.
        let draining = ahead <= rate * (recentChange ? 12 : 5) && idle >= (recentChange ? 3 : 7)
        let stuck = stalledFor >= (recentChange ? 1 : 4) && idle >= 1 && ahead < 2 * rate
        return draining || stuck
    }

    mutating func attempted(now: TimeInterval) {
        attempts += 1
        retryAfter = now + 5
    }
}
