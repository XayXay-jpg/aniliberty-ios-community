//
//  PlayerNowPlayingManager.swift
//  Anilibria
//
//  Created by Antigravity on 28.09.2026.
//

import AVFoundation
import Combine
import Foundation
import Kingfisher
import MediaPlayer
import UIKit

protocol PlayerNowPlayingManagerDelegate: AnyObject {
    func remoteCommandPlay()
    func remoteCommandPause()
    func remoteCommandTogglePlayPause()
    func remoteCommandNextTrack() -> Bool
    func remoteCommandPreviousTrack() -> Bool
    func remoteCommandSkip(interval: TimeInterval)
    func remoteCommandSeek(to time: TimeInterval)
    func audioSessionRouteDisconnected()
    func audioSessionRouteReconnected()
    func audioSessionInterruptionBegan()
    func audioSessionInterruptionEnded(shouldResume: Bool)
    func audioSessionMediaServicesLost()
    func audioSessionMediaServicesReset()
}

final class PlayerNowPlayingManager {
    // Activation may block while hardware routes change. Keep all activation and
    // deactivation requests ordered, including requests from successive players.
    private static let audioSessionQueue = DispatchQueue(label: "tv.anilibria.audio-session")
    weak var delegate: PlayerNowPlayingManagerDelegate?

    private var isListening = false
    private var currentArtworkImage: UIImage?
    private var currentArtworkURL: URL?

    private var currentTitle: String = ""
    private var currentSeriesName: String = ""
    private var currentDuration: Double = 0
    private var currentPosition: Double = 0
    private var currentPlaybackRate: Double = 1.0
    private var currentIsPlaying: Bool = false
    private var currentQueueIndex: Int = 0
    private var currentQueueCount: Int = 0

    private var notificationTokens: [NSObjectProtocol] = []
    private var artworkTask: DownloadTask?

    private var commandTargets: [(MPRemoteCommand, Any)] = []

    func startListening(delegate: PlayerNowPlayingManagerDelegate) {
        self.delegate = delegate
        guard !isListening else { return }
        isListening = true

        DispatchQueue.main.async {
            UIApplication.shared.beginReceivingRemoteControlEvents()
        }

        setupRemoteCommands()
        setupAudioSessionNotifications()
        publishNowPlaying()
    }

    func stopListening() {
        guard isListening else { return }
        isListening = false

        DispatchQueue.main.async {
            UIApplication.shared.endReceivingRemoteControlEvents()
        }

        removeRemoteCommands()
        removeAudioSessionNotifications()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if #available(iOS 13.0, *) {
            MPNowPlayingInfoCenter.default().playbackState = .stopped
        }
        artworkTask?.cancel()
        artworkTask = nil
        currentArtworkImage = nil
        currentArtworkURL = nil
        delegate = nil
        Self.audioSessionQueue.async {
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            } catch {
                PlaybackDiagnostics.record("audio deactivation failed code=\((error as NSError).code)")
            }
        }
    }

    // MARK: - Setup AudioSession & Mode

    func activateAudioSession(completion: @escaping (Result<Void, Error>) -> Void) {
        Self.audioSessionQueue.async {
            let result = Result { try self.activateAudioSession() }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func activateAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        // Playback already supports AirPlay and Bluetooth A2DP. Explicit allowAirPlay
        // is only valid with playAndRecord and can fail with OSStatus -50 here.
        let options: AVAudioSession.CategoryOptions = []
        var stage = "configure"
        do {
            if session.category != .playback || session.mode != .moviePlayback || session.categoryOptions != options {
                try session.setCategory(.playback, mode: .moviePlayback, options: options)
            }
            stage = "activate"
            try session.setActive(true)
            PlaybackDiagnostics.record("audio active route=\(session.currentRoute.outputs.map { $0.portType.rawValue })")
        } catch {
            let failure = error as NSError
            PlaybackDiagnostics.record("audio session failed stage=\(stage) domain=\(failure.domain) code=\(failure.code)")
            throw error
        }
    }

    /// MediaPlayer can call handlers outside the main queue. Accepted commands execute serially.
    private func performCommand(_ action: @escaping (PlayerNowPlayingManagerDelegate) -> MPRemoteCommandHandlerStatus) -> MPRemoteCommandHandlerStatus {
        if Thread.isMainThread {
            guard isListening, let delegate else { return .commandFailed }
            return action(delegate)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isListening, let delegate = self.delegate else { return }
            _ = action(delegate)
        }
        return .success
    }

    // MARK: - Remote Commands (AirPods, Apple Watch, Lock Screen, Control Center)

    private func setupRemoteCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()
        removeRemoteCommands()

        commandCenter.playCommand.isEnabled = true
        commandTargets.append((commandCenter.playCommand, commandCenter.playCommand.addTarget { [weak self] _ in
            self?.performCommand { $0.remoteCommandPlay(); return .success } ?? .commandFailed
        }))
        commandCenter.pauseCommand.isEnabled = true
        commandTargets.append((commandCenter.pauseCommand, commandCenter.pauseCommand.addTarget { [weak self] _ in
            self?.performCommand { $0.remoteCommandPause(); return .success } ?? .commandFailed
        }))
        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandTargets.append((commandCenter.togglePlayPauseCommand, commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            self?.performCommand { $0.remoteCommandTogglePlayPause(); return .success } ?? .commandFailed
        }))

        // AirPods double/triple presses send next/previous track commands.
        commandCenter.nextTrackCommand.isEnabled = true
        commandTargets.append((commandCenter.nextTrackCommand, commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            self?.performCommand { $0.remoteCommandNextTrack() ? .success : .commandFailed } ?? .commandFailed
        }))
        commandCenter.previousTrackCommand.isEnabled = true
        commandTargets.append((commandCenter.previousTrackCommand, commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            self?.performCommand { $0.remoteCommandPreviousTrack() ? .success : .commandFailed } ?? .commandFailed
        }))
        commandCenter.skipForwardCommand.isEnabled = true
        commandCenter.skipForwardCommand.preferredIntervals = [15]
        commandTargets.append((commandCenter.skipForwardCommand, commandCenter.skipForwardCommand.addTarget { [weak self] event in
            guard let event = event as? MPSkipIntervalCommandEvent, event.interval.isFinite, event.interval > 0 else { return .commandFailed }
            let interval = event.interval
            return self?.performCommand { $0.remoteCommandSkip(interval: interval); return .success } ?? .commandFailed
        }))
        commandCenter.skipBackwardCommand.isEnabled = true
        commandCenter.skipBackwardCommand.preferredIntervals = [15]
        commandTargets.append((commandCenter.skipBackwardCommand, commandCenter.skipBackwardCommand.addTarget { [weak self] event in
            guard let event = event as? MPSkipIntervalCommandEvent, event.interval.isFinite, event.interval > 0 else { return .commandFailed }
            let interval = event.interval
            return self?.performCommand { $0.remoteCommandSkip(interval: -interval); return .success } ?? .commandFailed
        }))
        commandCenter.changePlaybackPositionCommand.isEnabled = true
        commandTargets.append((commandCenter.changePlaybackPositionCommand, commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent, event.positionTime.isFinite else { return .commandFailed }
            let position = event.positionTime
            return self?.performCommand { $0.remoteCommandSeek(to: position); return .success } ?? .commandFailed
        }))
    }

    private func removeRemoteCommands() {
        for (command, target) in commandTargets {
            command.removeTarget(target)
        }
        commandTargets.removeAll()
    }

    // MARK: - Audio Session Notifications (Earbud removal, interruptions)

    private func setupAudioSessionNotifications() {
        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            guard let self, self.isListening,
                  let value = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: value) else { return }
            PlaybackDiagnostics.record("audio route change reason=\(reason.rawValue)")
            if reason == .oldDeviceUnavailable {
                self.delegate?.audioSessionRouteDisconnected()
            } else if reason == .newDeviceAvailable || reason == .routeConfigurationChange {
                // Recheck existing intent, never infer ear insertion from a route notification.
                self.delegate?.audioSessionRouteReconnected()
            }
            self.publishNowPlaying()
        })
        notificationTokens.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            guard let self, self.isListening,
                  let value = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
            PlaybackDiagnostics.record("audio interruption type=\(type.rawValue)")
            if type == .began {
                self.delegate?.audioSessionInterruptionBegan()
            } else {
                let options = AVAudioSession.InterruptionOptions(rawValue: notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                self.delegate?.audioSessionInterruptionEnded(shouldResume: options.contains(.shouldResume))
            }
        })
        notificationTokens.append(center.addObserver(forName: AVAudioSession.mediaServicesWereLostNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.isListening else { return }
            PlaybackDiagnostics.record("audio media services lost")
            self.delegate?.audioSessionMediaServicesLost()
        })
        notificationTokens.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.isListening else { return }
            PlaybackDiagnostics.record("audio media services reset")
            self.delegate?.audioSessionMediaServicesReset()
        })
    }

    private func removeAudioSessionNotifications() {
        notificationTokens.forEach { NotificationCenter.default.removeObserver($0) }
        notificationTokens.removeAll()
    }

    // MARK: - Now Playing Info Center (Lock Screen, Dynamic Island, Control Center, Apple Watch)

    private var lastPublishedWallTime: CFAbsoluteTime = 0
    private var lastPublishedPosition: Double = 0

    func updateItem(
        title: String,
        seriesName: String,
        artworkURL: URL?,
        canGoNext: Bool,
        canGoPrevious: Bool,
        queueIndex: Int,
        queueCount: Int
    ) {
        self.currentTitle = title
        self.currentSeriesName = seriesName
        self.currentQueueIndex = max(queueIndex - 1, 0)
        self.currentQueueCount = queueCount

        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = true
        MPRemoteCommandCenter.shared().previousTrackCommand.isEnabled = true

        currentPosition = 0
        currentDuration = 0
        currentIsPlaying = false
        if currentArtworkURL != artworkURL {
            artworkTask?.cancel()
            currentArtworkURL = artworkURL
            currentArtworkImage = nil
            loadArtwork(from: artworkURL)
        }

        lastPublishedWallTime = CFAbsoluteTimeGetCurrent()
        lastPublishedPosition = currentPosition
        publishNowPlaying()
    }

    func updatePlayback(
        currentTime: Double,
        duration: Double,
        isPlaying: Bool,
        playbackRate: Double,
        force: Bool = false
    ) {
        guard currentTime.isFinite, duration.isFinite, playbackRate.isFinite else { return }
        let now = CFAbsoluteTimeGetCurrent()
        let stateChanged = (self.currentIsPlaying != isPlaying)
        let rateChanged = (self.currentPlaybackRate != playbackRate)
        let durationChanged = abs(self.currentDuration - duration) > 0.5
        let timeSinceLastPublish = now - lastPublishedWallTime

        let expectedPosition: Double
        if currentIsPlaying {
            expectedPosition = lastPublishedPosition + (timeSinceLastPublish * currentPlaybackRate)
        } else {
            expectedPosition = lastPublishedPosition
        }
        let drift = abs(currentTime - expectedPosition)

        self.currentPosition = currentTime
        self.currentDuration = duration
        self.currentIsPlaying = isPlaying
        self.currentPlaybackRate = playbackRate

        if force || stateChanged || rateChanged || durationChanged || drift > 2.0 || timeSinceLastPublish >= 10.0 {
            lastPublishedWallTime = now
            lastPublishedPosition = currentTime
            publishNowPlaying()
        }
    }

    private func publishNowPlaying() {
        guard isListening else { return }

        var info: [String: Any] = [:]
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        let title = currentTitle.isEmpty ? (currentSeriesName.isEmpty ? "AniLibria" : currentSeriesName) : currentTitle
        info[MPMediaItemPropertyTitle] = title
        if !currentSeriesName.isEmpty {
            info[MPMediaItemPropertyArtist] = currentSeriesName
        }
        info[MPMediaItemPropertyAlbumTitle] = "AniLibria"
        info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = currentQueueIndex
        info[MPNowPlayingInfoPropertyPlaybackQueueCount] = currentQueueCount

        let duration = currentDuration > 0 ? currentDuration : 0.0
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentPosition

        info[MPNowPlayingInfoPropertyPlaybackRate] = currentIsPlaying ? currentPlaybackRate : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0

        if let artworkImage = currentArtworkImage {
            let artwork = MPMediaItemArtwork(boundsSize: artworkImage.size) { _ in artworkImage }
            info[MPMediaItemPropertyArtwork] = artwork
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if #available(iOS 13.0, *) {
            MPNowPlayingInfoCenter.default().playbackState = currentIsPlaying ? .playing : .paused
        }
    }

    private func loadArtwork(from url: URL?) {
        guard let url else { return }
        artworkTask = KingfisherManager.shared.retrieveImage(with: url) { [weak self] result in
            guard let self, self.isListening, self.currentArtworkURL == url else { return }
            if case .success(let imageResult) = result {
                self.currentArtworkImage = imageResult.image
                self.publishNowPlaying()
            }
        }
    }
}
