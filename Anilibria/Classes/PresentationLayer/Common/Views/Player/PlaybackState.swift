import Foundation
import os.log

/// User intent is independent of AVPlayer's rate, buffering and seek observations.
struct PlaybackIntent {
    private(set) var wantsPlayback = false
    private(set) var isInterrupted = false
    private(set) var mediaServicesUnavailable = false
    private(set) var requiresUserAction = false

    var canPlay: Bool {
        wantsPlayback && !isInterrupted && !mediaServicesUnavailable && !requiresUserAction
    }

    mutating func play() {
        wantsPlayback = true
        requiresUserAction = false
        // iOS does not guarantee an interruption-ended notification. Explicit Play
        // must be able to retry activation; AVAudioSession decides whether it is allowed.
        isInterrupted = false
    }

    mutating func activationFailed() { requiresUserAction = true }

    mutating func pause() { wantsPlayback = false }
    mutating func interruptionBegan() { isInterrupted = true }
    mutating func interruptionEnded(shouldResume: Bool) {
        isInterrupted = false
        if !shouldResume { requiresUserAction = true }
    }

    // A new Bluetooth route is not an ear-insertion event. Wait for a play command.
    mutating func routeDisconnected() { requiresUserAction = true }
    mutating func mediaServicesLost() { mediaServicesUnavailable = true }
    mutating func mediaServicesReset() {
        mediaServicesUnavailable = false
        isInterrupted = false
        wantsPlayback = false
        requiresUserAction = true
    }
}

enum PlaybackTime {
    static func position(_ time: Double, duration: Double?) -> Double? {
        guard time.isFinite else { return nil }
        if let duration, duration.isFinite, duration > 0 {
            return min(max(time, 0), duration)
        }
        return max(time, 0)
    }

    static func duration(_ value: Double) -> Double? {
        value.isFinite && value > 0 ? value : nil
    }
}

enum PlaybackDiagnostics {
    private static let log = OSLog(subsystem: "tv.anilibria.anilibria", category: "Playback")
    static func record(_ message: String) {
        os_log("%{public}@", log: log, type: .info, message)
    }
}
