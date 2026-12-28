import Combine
import UIKit
import AVKit

// MARK: - View Controller

final class PlayerViewController: BaseViewController {
    @IBOutlet var titleLabel: UILabel!
    @IBOutlet var pipButton: UIButton!
    @IBOutlet var playPauseButton: RippleButton!
    @IBOutlet var playPauseIconView: UIImageView!
    @IBOutlet var seriesSelectorLabel: UILabel!
    @IBOutlet var timeLeftLabel: UILabel!
    @IBOutlet var elapsedTimeLabel: UILabel!
    @IBOutlet var videoSliderView: PlayerProgressView!
    @IBOutlet var playerContainer: PlayerContainerView!
    @IBOutlet var nextContainer: UIView!
    @IBOutlet var previousContainer: UIView!
    @IBOutlet var loaderContainer: UIView!
    @IBOutlet var container: UIView!
    @IBOutlet var skipContainer: SkipContainerView!
    @IBOutlet var topShadowView: ShadowView!
    @IBOutlet var bottomShadowView: ShadowView!

    var playerView: (any Player)!
    private let airplayView = AVRoutePickerView()
    private var pictureInPictureController: AVPictureInPictureController?
    private let timeFormatter = FormatterFactory.time.create()
    private var bag: AnyCancellable?
    private var hideUISubscriber: AnyCancellable?
    private var pipObservation: Any?
    private var playbackIntent = PlaybackIntent()
    private var isClosed = false
    private var isRestoringVideo = false
    private var loadGeneration = UUID()
    private var activationGeneration = UUID()
    private var needsClose = false
    private let userInteractionSubject = PassthroughSubject<Void, Never>()
    private let nowPlayingManager = PlayerNowPlayingManager()

    private var orientation: UIInterfaceOrientationMask = .all

    let viewModel: PlayerViewModel

    init(viewModel: PlayerViewModel) {
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
        self.modalPresentationStyle = .fullScreen
        self.modalPresentationCapturesStatusBarAppearance = true
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        playerView?.pause()
        nowPlayingManager.stopListening()
    }
    
    // MARK: - Life cycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        self.nowPlayingManager.startListening(delegate: self)
        self.setup()
        self.setupPlayer()
        self.setupAirPlay()
        self.setupPictureInPicture()

        let font: UIFont = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        self.timeLeftLabel.font = font
        self.elapsedTimeLabel.font = font

        self.topShadowView.shadowY = 20
        self.topShadowView.shadowRadius = 40
        self.topShadowView.shadowOpacity = 1
        self.topShadowView.shadowColor = .black
        self.bottomShadowView.shadowY = -50
        self.bottomShadowView.shadowRadius = 80
        self.bottomShadowView.shadowOpacity = 1
        self.bottomShadowView.shadowColor = .black

        let panRecognizer = UIPanGestureRecognizer(target: self, action: #selector(handle))
        let tapRecognizer = UITapGestureRecognizer(target: self, action: #selector(handle))
        tapRecognizer.cancelsTouchesInView = false
        tapRecognizer.delegate = self
        panRecognizer.delegate = self
        view.addGestureRecognizer(tapRecognizer)
        view.addGestureRecognizer(panRecognizer)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        viewModel.save()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            stopPlayback()
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let back = UIKeyCommand(
            input: UIKeyCommand.inputLeftArrow,
            modifierFlags: [],
            action: #selector(self.rewindBack)
        )

        let forward = UIKeyCommand(
            input: UIKeyCommand.inputRightArrow,
            modifierFlags: [],
            action: #selector(self.rewindForward)
        )

        let playPause = UIKeyCommand(
            input: UIKeyCommand.inputSpace,
            modifierFlags: [],
            action: #selector(self.playPauseAction(_:))
        )

        if #available(iOS 15.0, macCatalyst 15.0, *) {
            back.wantsPriorityOverSystemBehavior = true
            forward.wantsPriorityOverSystemBehavior = true
        }

        return [playPause, back, forward]
    }

    private func setup() {
        skipContainer.configure(with: viewModel.skipViewModel)
        viewModel.skipViewModel.skipHandler = { [weak self] time in
            self?.seek(to: time)
        }

        titleLabel.text = viewModel.seriesName
        if viewModel.playOnStartup { playbackIntent.play() }

        videoSliderView.set(duration: 0)
        setLoader(visible: true)

        viewModel.$orientation.sink { [weak self] value in
            self?.orientation = value.mask
            self?.updateOrientation()
        }.store(in: &subscribers)

        viewModel.$playItem
            .scan((nil, nil), { ($0.1, $1) })
            .sink { [weak self] (old, next) in
                if let next {
                    self?.set(playItem: next, previous: old)
                }
            }.store(in: &subscribers)

        viewModel.$playbackRate
            .sink { [weak self] rate in
                guard let self else { return }
                self.playerView.set(rate: rate)
                self.nowPlayingManager.updatePlayback(
                    currentTime: self.videoSliderView.progress,
                    duration: self.playerView.duration ?? 0,
                    isPlaying: self.playerView.isPlaying,
                    playbackRate: rate
                )
            }.store(in: &subscribers)

        NotificationCenter.default
            .publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in
                self?.viewModel.save()
            }.store(in: &subscribers)

        NotificationCenter.default
            .publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.pictureInPictureController?.isPictureInPictureActive != true {
                    self.playerView.enterBackground()
                }
            }.store(in: &subscribers)

        NotificationCenter.default
            .publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in
                self?.playerView.enterForeground()
            }.store(in: &subscribers)
    }

    private func setupPlayer() {
        self.playerContainer.addSubview(self.playerView)
        self.playerView.constraintEdgesToSuperview()

        self.playerView.getCurrentTime()
            .filter { [weak self] _ in
                !(self?.videoSliderView.isDragging ?? true) && !(self?.isRestoringVideo ?? true)
            }
            .sink(onNext: { [weak self] time in
                guard let self else { return }
                viewModel.update(time: time)
                videoSliderView.set(progress: time)
                nowPlayingManager.updatePlayback(
                    currentTime: time,
                    duration: playerView.duration ?? 0,
                    isPlaying: playerView.isPlaying,
                    playbackRate: viewModel.playbackRate
                )
            })
            .store(in: &subscribers)

        self.playerView.getBufferTime()
            .sink(onNext: { [weak self] time in
                self?.videoSliderView.set(buffering: time)
            })
            .store(in: &subscribers)

        self.playerView.getPlayChanges()
            .receive(on: DispatchQueue.main)
            .sink(onNext: { [weak self] value in
                guard let self else { return }
                let image: UIImage = value ? .System.pause : .System.play
                self.playPauseIconView.image = image
                self.viewModel.skipViewModel.isActive = value
                self.nowPlayingManager.updatePlayback(
                    currentTime: self.videoSliderView.progress,
                    duration: self.playerView.duration ?? 0,
                    isPlaying: value,
                    playbackRate: self.viewModel.playbackRate
                )
            })
            .store(in: &subscribers)

        Publishers.CombineLatest(
            playerView.getPlayChanges(),
            userInteractionSubject.throttle(
                for: .seconds(0.5),
                scheduler: DispatchQueue.main,
                latest: true
            )
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] isPlaiyng, _ in
            if isPlaiyng {
                self?.startAutoHiddingUI()
            } else {
                self?.stopAutoHiddingUI()
            }
        }.store(in: &subscribers)

        self.playerView.getStatusSequence()
            .sink(onNext: { [weak self] value in
                switch value {
                case .unknown, .waitingToPlay:
                    self?.setLoader(visible: true)
                default:
                    self?.setLoader(visible: false)
                }
            })
            .store(in: &subscribers)

        playerView.getEndEvents().sink { [weak self] in
            guard let self else { return }
            if !self.viewModel.playbackEnded() {
                self.playbackIntent.pause()
                self.playerView.pause()
                self.publishPlayback(force: true)
            }
        }.store(in: &subscribers)
        playerView.getErrors().sink { [weak self] error in
            self?.viewModel.markCurrentAssetUnavailable(error)
            self?.showPlaybackError(error)
        }.store(in: &subscribers)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self, !self.isClosed else { return }
                if self.playbackIntent.canPlay { self.resumePlayback() }
            }.store(in: &subscribers)

        playerContainer.didRequestRewind = { [weak self] in
            self?.apply(rewind: $0)
        }

        videoSliderView.didSelectProgress = { [weak self] time in
            self?.seek(to: time)
        }

        videoSliderView.changeValue = { [weak self] progress, duration in
            self?.updateLabels(progress: progress, duration: duration)
        }
    }

    private func startAutoHiddingUI() {
        hideUISubscriber = Timer.publish(every: 3, on: .main, in: .common)
            .autoconnect()
            .first()
            .sink(receiveValue: { [weak self] _ in
                self?.playerContainer.uiIsVisible = false
            })
    }

    private func stopAutoHiddingUI() {
        hideUISubscriber?.cancel()
    }

    func setupPictureInPicture() {
        if let layer = playerView.playerLayer,
           AVPictureInPictureController.isPictureInPictureSupported() {
            pipButton.isHidden = false
            pictureInPictureController = AVPictureInPictureController(playerLayer: layer)
            pictureInPictureController?.delegate = self

            pipObservation = pictureInPictureController?.observe(
                \AVPictureInPictureController.isPictureInPicturePossible,
                 options: [.initial, .new]
            ) { [weak self] _, change in
                DispatchQueue.main.async { [weak self] in
                    self?.pipButton.isEnabled = change.newValue ?? false
                }
            }
        } else {
            pipButton.isHidden = true
        }
    }

    private func apply(rewind time: Double) {
        guard time.isFinite, time != 0 else { return }
        seek(to: videoSliderView.progress + time)
    }

    private func seek(to time: Double) {
        guard !isClosed, let position = PlaybackTime.position(time, duration: playerView.duration) else { return }
        playerView.seek(to: position) { [weak self] completed in
            guard let self, !self.isClosed, completed else { return }
            self.videoSliderView.set(progress: position)
            self.viewModel.update(time: position)
            self.publishPlayback(force: true)
        }
    }

    private func resumePlayback() {
        guard !isClosed, !isRestoringVideo, playbackIntent.canPlay else {
            PlaybackDiagnostics.record("resume deferred closed=\(isClosed) restoring=\(isRestoringVideo) wanted=\(playbackIntent.wantsPlayback) interrupted=\(playbackIntent.isInterrupted) unavailable=\(playbackIntent.mediaServicesUnavailable) userAction=\(playbackIntent.requiresUserAction)")
            return
        }
        activationGeneration = UUID()
        let generation = activationGeneration
        nowPlayingManager.activateAudioSession { [weak self] result in
            guard let self, !self.isClosed, !self.isRestoringVideo,
                  self.activationGeneration == generation, self.playbackIntent.canPlay else { return }
            switch result {
            case .success:
                self.playerView.play()
                self.playerContainer.uiIsVisible = false
            case let .failure(error):
                self.playbackIntent.activationFailed()
                self.playerView.pause()
                self.showPlaybackError(error)
            }
        }
    }

    private func publishPlayback(force: Bool = false) {
        nowPlayingManager.updatePlayback(
            currentTime: videoSliderView.progress,
            duration: playerView.duration ?? 0,
            isPlaying: playerView.isPlaying,
            playbackRate: viewModel.playbackRate,
            force: force
        )
    }

    private func showPlaybackError(_ error: Error) {
        guard !isClosed, !(error is CancellationError) else { return }
        activationGeneration = UUID()
        isRestoringVideo = false
        playerView.pause()
        setLoader(visible: false)
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: "Не удалось воспроизвести видео", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Повторить", style: .default) { [weak self] _ in
            guard let self, let item = self.viewModel.playItem else { return }
            self.playbackIntent.play()
            self.set(playItem: item, startTime: self.videoSliderView.progress)
        })
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel) { [weak self] _ in
            self?.playbackIntent.pause()
        })
        present(alert, animated: true)
    }

    private func stopPlayback() {
        guard !isClosed else { return }
        isClosed = true
        activationGeneration = UUID()
        playbackIntent.pause()
        loadGeneration = UUID()
        bag?.cancel()
        hideUISubscriber?.cancel()
        playerView.pause()
        nowPlayingManager.stopListening()
        subscribers.removeAll()
        pipObservation = nil
    }

    @objc private func rewindForward() {
        self.apply(rewind: 15.0)
    }

    @objc private func rewindBack() {
        self.apply(rewind: -15.0)
    }

    private func setupAirPlay() {
        airplayView.tintColor = .white
        container.addSubview(airplayView)
        airplayView.constraintEdgesToSuperview()
    }

    private func updateLabels(progress: Double, duration: Double) {
        if duration == 0 {
            timeLeftLabel.text = "--:--"
            elapsedTimeLabel.text = "--:--"
        } else {
            timeLeftLabel.text = timeFormatter.string(from: progress)
            let elapsed = self.timeFormatter.string(from: duration - progress) ?? ""
            elapsedTimeLabel.text = "-\(elapsed)"
        }
    }

    private func set(playItem: PlayItem, previous: PlayItem? = nil, startTime: Double? = nil) {
        guard !isClosed else { return }
        activationGeneration = UUID()
        loadGeneration = UUID()
        let generation = loadGeneration
        isRestoringVideo = true
        let position = startTime ?? playItem.startTime
        bag?.cancel()
        seriesSelectorLabel.text = playItem.name
        videoSliderView.set(duration: 0)

        change(enabled: !playItem.isFirst, view: previousContainer)
        change(enabled: !playItem.isLast, view: nextContainer)

        let episodeTitle: String
        if let episode = playItem.value.episode {
            if let title = playItem.value.title, !title.isEmpty {
                episodeTitle = "\(episode) — \(title)"
            } else {
                episodeTitle = episode
            }
        } else {
            episodeTitle = playItem.value.title ?? "\(playItem.index + 1) \(L10n.Common.episode)"
        }

        nowPlayingManager.updateItem(
            title: episodeTitle,
            seriesName: viewModel.seriesName,
            artworkURL: playItem.value.preview ?? viewModel.seriesPoster,
            canGoNext: !playItem.isLast,
            canGoPrevious: !playItem.isFirst,
            queueIndex: playItem.index + 1,
            queueCount: viewModel.playlistCount
        )

        guard let url = playItem.url else {
            playerView.pause()
            showPlaybackError(AppError.plain(message: "Адрес видео недоступен."))
            return
        }
        setLoader(visible: true)
        bag = playerView.setVideo(url: url).sink(onNext: { [weak self] duration in
            guard let self, !self.isClosed, self.loadGeneration == generation else { return }
            self.viewModel.setPlaybackDuration(duration)
            self.videoSliderView.set(duration: duration ?? 0)
            self.playerView.seek(to: position) { [weak self] completed in
                guard let self, !self.isClosed, self.loadGeneration == generation else { return }
                self.isRestoringVideo = false
                if completed, let restored = PlaybackTime.position(position, duration: duration) {
                    self.videoSliderView.set(progress: restored)
                    self.viewModel.update(time: restored)
                }
                self.publishPlayback(force: true)
                // Even a cancelled restore must not lose the current user's playback intent.
                self.resumePlayback()
            }
        }, onError: { [weak self] error in
            guard let self, self.loadGeneration == generation else { return }
            self.viewModel.markCurrentAssetUnavailable(error)
            self.showPlaybackError(error)
        })
    }

    private func change(enabled: Bool, view: UIView) {
        view.isUserInteractionEnabled = enabled
        view.alpha = enabled ? 1 : 0.5
    }

    private func setLoader(visible: Bool) {
        UIView.animate(withDuration: 0.2) {
            self.loaderContainer.alpha = visible ? 1 : 0
        }
    }

    override var shouldAutorotate: Bool {
        return true
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        return orientation
    }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        return .from(mask: orientation)
    }

    override var prefersHomeIndicatorAutoHidden: Bool {
        return true
    }

    // MARK: - Actions

    override func viewWillTransition(
        to size: CGSize,
        with coordinator: UIViewControllerTransitionCoordinator
    ) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil, completion: { [weak self] _ in
            guard let self else { return }
            if needsClose {
                needsClose = false
                viewModel.back()
            }
        })
    }

    @IBAction func closeAction(_ sender: Any) {
        viewModel.save()
        stopPlayback()
        if UIDevice.current.userInterfaceIdiom == .pad {
            self.viewModel.back()
        } else {
            if needsClose { return }
            if orientation == .portrait {
                self.viewModel.back()
            } else {
                self.orientation = .portrait
                if UIScreen.main.interfaceOrientation == .portrait {
                    self.viewModel.back()
                } else {
                    self.needsClose = true
                    updateOrientation()
                }
            }
        }
    }

    private func updateOrientation() {
        if #available(iOS 16.0, *) {
            self.setNeedsUpdateOfSupportedInterfaceOrientations()
            if let windowScene = self.view.window?.windowScene {
                let geometryPreferences = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: orientation)
                windowScene.requestGeometryUpdate(geometryPreferences) { error in
                    print("requestGeometryUpdate error: \(error)")
                }
            }
        } else {
            let value: UIInterfaceOrientation
            if orientation == .landscapeLeft {
                value = .landscapeLeft
            } else if orientation == .landscapeRight {
                value = .landscapeRight
            } else if orientation == .portrait {
                value = .portrait
            } else {
                value = .unknown
            }
            if value != .unknown {
                UIDevice.current.setValue(value.rawValue, forKey: "orientation")
            }
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    @IBAction func playPauseAction(_ sender: Any) {
        remoteCommandTogglePlayPause()
    }

    @IBAction func runNextItemAction() {
        viewModel.selectNext()
    }

    @IBAction func runPreviousItemAction() {
        viewModel.selectPrevious()
    }

    @IBAction func settingAction(_ sender: Any) {
        viewModel.showSettings()
    }

    @IBAction func toogleVideoGravity() {
        playerView.toogleVideoGravity()
    }

    @IBAction func togglePictureInPictureMode(_ sender: UIButton) {
        guard let pipController = pictureInPictureController else { return }
        if pipController.isPictureInPictureActive == true {
            pipController.stopPictureInPicture()
        } else {
            pipController.startPictureInPicture()
        }
    }

    @IBAction func selectVideoDidTap() {
        viewModel.selectPlayItem()
    }

    @objc private func handle(recognizer: UIPanGestureRecognizer) {
        userInteractionSubject.send()
    }
}

extension PlayerViewController: AVPictureInPictureControllerDelegate {
    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}

extension PlayerViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        true
    }
}

private extension UIKeyCommand {
    static let inputSpace = " "
}

// MARK: - PlayerNowPlayingManagerDelegate (AirPods, Apple Watch, Control Center, Route Changes)

extension PlayerViewController: PlayerNowPlayingManagerDelegate {
    func remoteCommandPlay() {
        PlaybackDiagnostics.record("command play interrupted=\(playbackIntent.isInterrupted)")
        playbackIntent.play()
        resumePlayback()
    }
    func remoteCommandPause() {
        PlaybackDiagnostics.record("command pause")
        activationGeneration = UUID()
        playbackIntent.pause()
        playerView.pause()
        publishPlayback(force: true)
    }
    func remoteCommandTogglePlayPause() {
        if playbackIntent.canPlay { remoteCommandPause() } else { remoteCommandPlay() }
    }
    func remoteCommandNextTrack() -> Bool {
        guard !isClosed, viewModel.playItem != nil else { return false }
        apply(rewind: 15)
        return true
    }
    func remoteCommandPreviousTrack() -> Bool {
        guard !isClosed, viewModel.playItem != nil else { return false }
        apply(rewind: -15)
        return true
    }
    func remoteCommandSkip(interval: TimeInterval) { apply(rewind: interval) }
    func remoteCommandSeek(to time: TimeInterval) { seek(to: time) }

    func audioSessionRouteDisconnected() {
        activationGeneration = UUID()
        playbackIntent.routeDisconnected()
        playerView.pause()
        publishPlayback(force: true)
    }
    func audioSessionRouteReconnected() {
        // Ear detection uses the system play command. Route appearance alone cannot resume a paused player.
        if playbackIntent.canPlay { resumePlayback() }
    }
    func audioSessionInterruptionBegan() {
        activationGeneration = UUID()
        playbackIntent.interruptionBegan()
        playerView.pause()
        publishPlayback(force: true)
    }
    func audioSessionInterruptionEnded(shouldResume: Bool) {
        playbackIntent.interruptionEnded(shouldResume: shouldResume)
        resumePlayback()
    }
    func audioSessionMediaServicesLost() {
        activationGeneration = UUID()
        playbackIntent.mediaServicesLost()
        playerView.pause()
    }
    func audioSessionMediaServicesReset() {
        playbackIntent.mediaServicesReset()
        guard let item = viewModel.playItem else { return }
        set(playItem: item, startTime: videoSliderView.progress)
    }
}
