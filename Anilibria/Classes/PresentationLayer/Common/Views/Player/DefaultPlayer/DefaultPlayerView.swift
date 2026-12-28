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
    private var streamServer: HLSStagingServer?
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

        playerLayer?.player = nil
        player = nil
        asset = nil
        streamServer = nil
        stallTimer = nil
        // An external player cannot reach this device's loopback interface.
        let useCDN = HLSCDNDownload.allows(url) && url.pathExtension.lowercased() == "m3u8" &&
            !AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
        if !useCDN { attach(url: url) }

        return Future<Double?, Error> { [weak self] promise in
            self?.assetTask = Task { @MainActor [weak self] in
                do {
                    if useCDN {
                        let source = HLSPlaybackSource()
                        let server = try HLSStagingServer(playback: source)
                        do {
                            try await source.prepare(url)
                            let local = try await server.start()
                            try Task.checkCancellation()
                            guard let self, self.generation == loadID else { throw CancellationError() }
                            self.streamServer = server
                            AppConnectivity.shared.pathAvailability.dropFirst().filter { $0 }
                                .sink { _ in Task { await source.changeRoute() } }.store(in: &self.bag)
                            self.attach(url: local)
                        } catch URLError.unsupportedURL {
                            // Master playlists, encryption and separate tracks stay native.
                            try Task.checkCancellation()
                            guard let self, self.generation == loadID else { throw CancellationError() }
                            self.attach(url: url)
                        }
                    }
                    guard self?.generation == loadID, let asset = self?.asset,
                          let item = self?.player?.currentItem else { throw CancellationError() }
                    let playable = try await asset.load(.isPlayable)
                    guard playable else { throw PlaybackError.unplayable }
                    let loadedDuration = try await asset.load(.duration)
                    let characteristics = try await asset.load(.availableMediaCharacteristicsWithMediaSelectionOptions)
                    try Task.checkCancellation()
                    guard let self, self.generation == loadID else {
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
    private func attach(url: URL) {
        let asset = AVURLAsset(url: url)
        self.asset = asset
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        if !asset.url.isFileURL { item.preferredForwardBufferDuration = 30 }
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        self.player = player
        playerLayer?.player = isBackground ? nil : player
        observe(player: player, item: item, generation: generation)
        observeTime(player: player, generation: generation)
        startStallMonitoring()
        PlaybackDiagnostics.record("load begin generation=\(generation) local=\(url.isFileURL)")
    }

    private func startStallMonitoring() {
        stallTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                guard let self, self.requestedPlayback, !self.isSeeking, !self.didFinish else { return }
                let now = ProcessInfo.processInfo.systemUptime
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
