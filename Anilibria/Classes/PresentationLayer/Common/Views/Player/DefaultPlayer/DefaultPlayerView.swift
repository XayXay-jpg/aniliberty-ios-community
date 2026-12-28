import AVKit
import Combine
import UIKit

public final class DefaultPlayerView: UIView, Player {
    private let secondsRelay = CurrentValueSubject<Double, Never>(0)
    private let bufferingRelay = CurrentValueSubject<ClosedRange<Double>?, Never>(nil)
    private let playRelay = CurrentValueSubject<Bool, Never>(false)
    private let statusRelay = CurrentValueSubject<PlayerStatus, Never>(.unknown)
    private let endRelay = PassthroughSubject<Void, Never>()
    private let errorRelay = PassthroughSubject<Error, Never>()
    private var bag = Set<AnyCancellable>()
    private var timeObserver: (player: AVPlayer, token: Any)?
    private var assetTask: Task<Void, Never>?
    private var asset: AVURLAsset?
    private var generation = UUID()
    private var seekID = UUID()
    private var pendingSeekCompletion: ((Bool) -> Void)?
    private var isSeeking = false
    private var requestedPlayback = false
    private var playbackRate: Double = 1
    private var didFinish = false
    private var isBackground = false
    private var stallTimer: AnyCancellable?
    private var lastProgressTime = ProcessInfo.processInfo.systemUptime
    private var lastPosition: Double = 0
    private var pathSubscription: AnyCancellable?
    private var recovery = StreamRecovery()
    private var standby: AVPlayer?
    private var preparingSince: TimeInterval = 0
    private var lastStallReport: Double = 0

    public private(set) var duration: Double?
    public private(set) var isPlaying = false {
        didSet {
            if oldValue != isPlaying { playRelay.send(isPlaying) }
        }
    }
    public override static var layerClass: AnyClass { AVPlayerLayer.self }
    public var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
    private var player: AVPlayer?

    public override init(frame: CGRect) { super.init(frame: frame) }
    required init?(coder: NSCoder) { super.init(coder: coder) }

    public func getCurrentTime() -> AnyPublisher<Double, Never> {
        secondsRelay.removeDuplicates().eraseToAnyPublisher()
    }
    public func getBufferTime() -> AnyPublisher<ClosedRange<Double>?, Never> {
        bufferingRelay.removeDuplicates().eraseToAnyPublisher()
    }
    public func getPlayChanges() -> AnyPublisher<Bool, Never> {
        playRelay.removeDuplicates().eraseToAnyPublisher()
    }
    public func getStatusSequence() -> AnyPublisher<PlayerStatus, Never> {
        statusRelay.removeDuplicates().eraseToAnyPublisher()
    }
    public func getEndEvents() -> AnyPublisher<Void, Never> { endRelay.eraseToAnyPublisher() }
    public func getErrors() -> AnyPublisher<Error, Never> { errorRelay.eraseToAnyPublisher() }

    public func setVideo(url: URL) -> AnyPublisher<Double?, Error> {
        discardStandby()
        pathSubscription = nil
        recovery = StreamRecovery()
        if !url.isFileURL {
            pathSubscription = AppConnectivity.shared.pathAvailability.sink { [weak self] available in
                guard let self else { return }
                self.discardStandby()
                self.recovery.pathChanged(available: available, now: ProcessInfo.processInfo.systemUptime)
            }
        }
        generation = UUID()
        let loadID = generation
        cancelSeek()
        assetTask?.cancel()
        asset?.cancelLoading()
        bag.removeAll()
        removeTimeObserver()
        player?.pause()
        requestedPlayback = false
        isPlaying = false
        duration = nil
        didFinish = false
        secondsRelay.send(0)
        bufferingRelay.send(nil)
        statusRelay.send(.unknown)
        lastProgressTime = ProcessInfo.processInfo.systemUptime
        lastPosition = 0

        let asset = AVURLAsset(url: url)
        self.asset = asset
        let item = makeItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        self.player = player
        playerLayer?.player = isBackground ? nil : player
        observe(player: player, item: item, generation: loadID)
        observeTime(player: player, generation: loadID)
        startStallMonitoring()
        PlaybackDiagnostics.record("load begin generation=\(loadID) local=\(url.isFileURL)")

        return Future<Double?, Error> { [weak self] promise in
            self?.assetTask = Task { @MainActor [weak self, weak item] in
                do {
                    let playable = try await asset.load(.isPlayable)
                    guard playable else { throw PlaybackError.unplayable }
                    let loadedDuration = try await asset.load(.duration)
                    let characteristics = try await asset.load(.availableMediaCharacteristicsWithMediaSelectionOptions)
                    try Task.checkCancellation()
                    guard let self, let item, self.generation == loadID else {
                        promise(.failure(CancellationError()))
                        return
                    }
                    if characteristics.contains(.audible),
                       let group = asset.mediaSelectionGroup(forMediaCharacteristic: .audible),
                       item.currentMediaSelection.selectedMediaOption(in: group) == nil,
                       let option = group.defaultOption ?? group.options.first {
                        item.select(option, in: group)
                    }
                    self.duration = PlaybackTime.duration(loadedDuration.seconds)
                    PlaybackDiagnostics.record("load ready generation=\(loadID) duration=\(self.duration ?? 0)")
                    promise(.success(self.duration))
                } catch {
                    guard let self, self.generation == loadID, !Task.isCancelled else {
                        promise(.failure(CancellationError()))
                        return
                    }
                    self.requestedPlayback = false
                    self.statusRelay.send(.failed)
                    PlaybackDiagnostics.record("load failed code=\((error as NSError).code)")
                    promise(.failure(error))
                }
            }
        }
        .receive(on: DispatchQueue.main)
        .eraseToAnyPublisher()
    }

    public func set(time: Double) { seek(to: time) { _ in } }

    public func seek(to time: Double, completion: @escaping (Bool) -> Void) {
        guard let position = PlaybackTime.position(time, duration: duration), let player else {
            completion(false)
            return
        }
        discardStandby()
        recovery.resetBuffer()
        cancelSeek()
        let id = UUID()
        seekID = id
        let loadID = generation
        pendingSeekCompletion = completion
        isSeeking = true
        didFinish = false
        statusRelay.send(.waitingToPlay)
        PlaybackDiagnostics.record("seek begin position=\(position)")
        // A small tolerance lets HLS use a nearby decoded frame instead of an exact costly seek.
        let tolerance = CMTime(seconds: 0.1, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self, weak player] completed in
            DispatchQueue.main.async {
                guard let self, let player, self.generation == loadID, self.seekID == id else { return }
                let callback = self.pendingSeekCompletion
                self.pendingSeekCompletion = nil
                self.isSeeking = false
                if completed, let current = PlaybackTime.position(player.currentTime().seconds, duration: self.duration) {
                    self.secondsRelay.send(current)
                }
                self.lastProgressTime = ProcessInfo.processInfo.systemUptime
                PlaybackDiagnostics.record("seek end completed=\(completed)")
                self.updateStatus(player: player)
                callback?(completed)
            }
        }
    }

    private func cancelSeek() {
        seekID = UUID()
        let callback = pendingSeekCompletion
        pendingSeekCompletion = nil
        isSeeking = false
        player?.currentItem?.cancelPendingSeeks()
        callback?(false)
    }

    public func set(rate: Double) {
        guard rate.isFinite, rate > 0, rate <= 2 else { return }
        playbackRate = rate
        if requestedPlayback { player?.rate = Float(rate) }
    }
    public func play() {
        if !requestedPlayback { lastProgressTime = ProcessInfo.processInfo.systemUptime }
        requestedPlayback = true
        player?.rate = Float(playbackRate)
    }
    public func pause() {
        discardStandby()
        recovery.resetBuffer()
        requestedPlayback = false
        player?.pause()
        isPlaying = false
    }
    public func togglePlay() { requestedPlayback ? pause() : play() }

    public func toogleVideoGravity() {
        switch playerLayer?.videoGravity {
        case .resizeAspect: playerLayer?.videoGravity = .resizeAspectFill
        case .resizeAspectFill: playerLayer?.videoGravity = .resize
        default: playerLayer?.videoGravity = .resizeAspect
        }
    }
    public func enterBackground() {
        isBackground = true
        playerLayer?.player = nil
    }
    public func enterForeground() {
        isBackground = false
        playerLayer?.player = player
    }

    private func observe(player: AVPlayer, item: AVPlayerItem, generation loadID: UUID) {
        Publishers.CombineLatest(item.publisher(for: \.status), player.publisher(for: \.timeControlStatus))
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak player, weak item] _, _ in
                guard let self, let player, let item, self.generation == loadID else { return }
                if item.status == .failed {
                    self.fail(item.error ?? PlaybackError.unplayable)
                } else {
                    self.updateStatus(player: player)
                }
                PlaybackDiagnostics.record("state item=\(item.status.rawValue) control=\(player.timeControlStatus.rawValue) waiting=\(player.reasonForWaitingToPlay?.rawValue ?? "none")")
            }.store(in: &bag)

        item.publisher(for: \.loadedTimeRanges)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak player] ranges in
                guard let self, self.generation == loadID else { return }
                let position = player?.currentTime().seconds ?? 0
                let validRanges = ranges.map(\.timeRangeValue).filter {
                    $0.start.seconds.isFinite && $0.end.seconds.isFinite && $0.start.seconds <= $0.end.seconds
                }
                let range = validRanges.first(where: { $0.start.seconds <= position && position <= $0.end.seconds })
                    ?? validRanges.first
                self.bufferingRelay.send(range.map { $0.start.seconds...$0.end.seconds })
            }.store(in: &bag)

        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.generation == loadID, !self.didFinish else { return }
                self.discardStandby()
                self.didFinish = true
                self.requestedPlayback = false
                self.isPlaying = false
                self.endRelay.send(())
            }.store(in: &bag)
        NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self, self.generation == loadID else { return }
                self.fail(notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error ?? PlaybackError.unplayable)
            }.store(in: &bag)
        for name in [AVPlayerItem.playbackStalledNotification, AVPlayerItem.newErrorLogEntryNotification, AVPlayerItem.newAccessLogEntryNotification] {
            NotificationCenter.default.publisher(for: name, object: item)
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak item] notification in
                    guard let self, self.generation == loadID else { return }
                    let access = item?.accessLog()?.events.last
                    let errorCode = item?.errorLog()?.events.last?.errorStatusCode ?? 0
                    PlaybackDiagnostics.record("HLS event=\(notification.name.rawValue) bitrate=\(access?.observedBitrate ?? 0) stalls=\(access?.numberOfStalls ?? 0) errorCode=\(errorCode)")
                }.store(in: &bag)
        }
    }

    private func updateStatus(player: AVPlayer) {
        isPlaying = player.timeControlStatus == .playing
        if isSeeking { statusRelay.send(.waitingToPlay); return }
        switch player.timeControlStatus {
        case .playing: statusRelay.send(.playing)
        case .waitingToPlayAtSpecifiedRate: statusRelay.send(.waitingToPlay)
        case .paused: statusRelay.send(.pause)
        @unknown default: statusRelay.send(.unknown)
        }
    }
    private func fail(_ error: Error) {
        discardStandby()
        requestedPlayback = false
        player?.pause()
        isPlaying = false
        statusRelay.send(.failed)
        errorRelay.send(error)
        PlaybackDiagnostics.record("playback failed code=\((error as NSError).code)")
    }
    private func observeTime(player: AVPlayer, generation loadID: UUID) {
        let token = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            guard let self, self.generation == loadID,
                  let position = PlaybackTime.position(time.seconds, duration: self.duration) else { return }
            if abs(position - self.lastPosition) > 0.01 {
                self.lastPosition = position
                self.lastProgressTime = ProcessInfo.processInfo.systemUptime
            }
            self.secondsRelay.send(position)
        }
        timeObserver = (player, token)
    }
    private func removeTimeObserver() {
        if let observation = timeObserver {
            observation.player.removeTimeObserver(observation.token)
            timeObserver = nil
        }
    }
    private func makeItem(asset: AVURLAsset) -> AVPlayerItem {
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        if !asset.url.isFileURL { item.preferredForwardBufferDuration = 30 }
        return item
    }

    private func discardStandby() {
        let old = standby
        standby = nil
        old?.currentItem?.cancelPendingSeeks()
        old?.currentItem?.asset.cancelLoading()
    }

    private func checkStream(now: TimeInterval) {
        guard let url = asset?.url, !url.isFileURL, let duration, let player,
              let item = player.currentItem, item.status == .readyToPlay else { return }
        let position = player.currentTime().seconds
        let end = item.loadedTimeRanges.map(\.timeRangeValue).first {
            $0.start.seconds <= position && position <= $0.end.seconds
        }?.end.seconds
        guard recovery.shouldPrepare(now: now, position: position, duration: duration, end: end,
                                     rate: playbackRate, stalledFor: now - lastProgressTime) else {
            discardStandby()
            return
        }

        // Keep the original buffer playing while a fresh asset opens its own HLS requests.
        if standby == nil {
            let next = AVPlayer(playerItem: makeItem(asset: AVURLAsset(url: url)))
            standby = next
            preparingSince = now
            next.seek(to: CMTime(seconds: position, preferredTimescale: 600))
            PlaybackDiagnostics.record("HLS preparing replacement")
            return
        }
        guard let next = standby else { return }
        if next.currentItem?.status == .failed || now - preparingSince >= 12 {
            discardStandby()
            recovery.attempted(now: now)
            return
        }
        guard let replacement = next.currentItem, replacement.status == .readyToPlay,
              let replacementAsset = replacement.asset as? AVURLAsset,
              (end ?? position) - position <= 2 * playbackRate else { return }
        // A paused, detached player can defer seek completion until attached.
        // Confirm that the actual target segment is available before swapping.
        let target = player.currentTime()
        guard replacement.loadedTimeRanges.map(\.timeRangeValue).contains(where: {
            $0.start.seconds <= target.seconds && $0.end.seconds >= min(duration - 0.25, target.seconds + playbackRate)
        }) else { return }
        next.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        installStandby(next, item: replacement, asset: replacementAsset)
    }

    private func installStandby(_ next: AVPlayer, item: AVPlayerItem, asset: AVURLAsset) {
        standby = nil
        generation = UUID()
        bag.removeAll()
        removeTimeObserver()
        player?.pause()
        self.asset?.cancelLoading()
        self.asset = asset
        player = next
        playerLayer?.player = isBackground ? nil : next
        bufferingRelay.send(nil)
        lastProgressTime = ProcessInfo.processInfo.systemUptime
        recovery.attempted(now: lastProgressTime)
        recovery.resetBuffer()
        observe(player: next, item: item, generation: generation)
        observeTime(player: next, generation: generation)
        next.playImmediately(atRate: Float(playbackRate))
        PlaybackDiagnostics.record("HLS replacement active")
    }

    private func startStallMonitoring() {
        stallTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                guard let self, self.requestedPlayback, !self.isSeeking, !self.didFinish else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.checkStream(now: now)
                guard now - self.lastProgressTime >= 5, now - self.lastStallReport >= 5 else { return }
                self.lastStallReport = now
                let buffer = self.bufferingRelay.value
                PlaybackDiagnostics.record("no progress seconds=\(now - self.lastProgressTime) position=\(self.lastPosition) buffer=\(String(describing: buffer)) control=\(self.player?.timeControlStatus.rawValue ?? -1) waiting=\(self.player?.reasonForWaitingToPlay?.rawValue ?? "none")")
            }
    }
    deinit {
        assetTask?.cancel()
        asset?.cancelLoading()
        stallTimer?.cancel()
        removeTimeObserver()
        player?.pause()
    }
}

private enum PlaybackError: LocalizedError {
    case unplayable
    var errorDescription: String? { "Не удалось воспроизвести видео. Повторите загрузку серии." }
}
