import XCTest
import UIKit
import AVFoundation
import Combine
@testable import AniLiberty

final class PlayerControllerStabilityTests: XCTestCase {
    @MainActor func testPlayButtonRecoversAfterEarbudInterruptionWithoutEndNotification() {
        let (controller, player) = makeController()
        controller.remoteCommandSeek(to: 69)
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil,
                                        userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                                        userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: nil,
                                        userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue])
        XCTAssertEqual(player.playCount, 0)
        let played = expectation(description: "play button resumes without interruption end")
        let subscription = player.playing.filter { $0 }.prefix(1).sink { _ in played.fulfill() }
        controller.playPauseAction(controller.playPauseButton as Any)
        wait(for: [played], timeout: 5)
        XCTAssertEqual(player.playCount, 1)
        XCTAssertEqual(player.seeks.last, 69)
        withExtendedLifetime(subscription) {}
    }

    @MainActor func testSystemPlayRecoversAfterInterruptionWithoutEndNotification() {
        let (controller, player) = makeController()
        controller.audioSessionInterruptionBegan()
        controller.audioSessionRouteReconnected()
        XCTAssertEqual(player.playCount, 0)
        let played = expectation(description: "system play resumes")
        let subscription = player.playing.filter { $0 }.prefix(1).sink { _ in played.fulfill() }
        controller.remoteCommandPlay()
        wait(for: [played], timeout: 5)
        XCTAssertEqual(player.playCount, 1)
        withExtendedLifetime(subscription) {}
    }

    @MainActor func testManualPauseCancelsPendingActivationAndRouteCannotResume() {
        let (controller, player) = makeController()
        controller.remoteCommandPlay()
        controller.remoteCommandPause()
        controller.audioSessionRouteReconnected()
        controller.audioSessionInterruptionEnded(shouldResume: true)
        let checked = expectation(description: "activation callbacks finished")
        // The shared serial audio queue delivers this completion after the earlier activation.
        PlayerNowPlayingManager().activateAudioSession { result in
            if case let .failure(error) = result { XCTFail("\(error)") }
            XCTAssertEqual(player.playCount, 0)
            XCTAssertFalse(player.isPlaying)
            checked.fulfill()
        }
        wait(for: [checked], timeout: 5)
    }

    @MainActor func testRemoteDoubleTripleAndScrubbingPreservePause() {
        let (controller, player) = makeController()
        XCTAssertTrue(controller.remoteCommandNextTrack())
        XCTAssertEqual(player.seeks.last, 15)
        XCTAssertTrue(controller.remoteCommandPreviousTrack())
        XCTAssertEqual(player.seeks.last, 0)
        controller.remoteCommandSeek(to: 300)
        XCTAssertEqual(player.seeks.last, 120)
        controller.remoteCommandSkip(interval: -15)
        XCTAssertEqual(player.seeks.last, 105)
        XCTAssertEqual(player.playCount, 0)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(controller.viewModel.playItem?.index, 0)
    }
    @MainActor func testThirtyControllersReleaseCommandTargetsAndSubscriptions() {
        for _ in 0..<30 {
            weak var released: PlayerViewController?
            autoreleasepool {
                let (controller, _) = makeController()
                released = controller
            }
            XCTAssertNil(released)
        }
    }
    @MainActor func testSkipButtonsSeekToExactBoundariesAndRespectWatch() {
        let (controller, player) = makeController()
        let skip = controller.viewModel.skipViewModel
        skip.set(mode: .manual)
        player.time.send(12.9)
        XCTAssertFalse(controller.skipContainer.isHidden)
        controller.skipContainer.skipButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(player.seeks.last, 30)
        XCTAssertTrue(controller.skipContainer.isHidden)
        player.time.send(105.4)
        controller.skipContainer.watchButton.sendActions(for: .touchUpInside)
        player.time.send(106)
        XCTAssertFalse(skip.canSkip)
        player.time.send(85)
        player.time.send(101)
        controller.skipContainer.skipButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(player.seeks.last, 115)
    }

    @MainActor func testAutoSkipRestartsOnNewEpisodeAndModeChange() {
        let (controller, player) = makeController()
        let skip = controller.viewModel.skipViewModel
        player.time.send(12)
        skip.set(mode: .disabled)
        XCTAssertFalse(skip.canSkip)
        skip.set(mode: .manual)
        XCTAssertTrue(skip.canSkip)
        skip.set(mode: .automatic)
        XCTAssertEqual(skip.autoSkipTimeLeft, 5)
        skip.set(item: controller.viewModel.playItem)
        player.time.send(13)
        XCTAssertTrue(skip.canSkip)
        let skipped = expectation(description: "automatic seek")
        let subscription = player.time.filter { $0 == 30 }.sink { _ in skipped.fulfill() }
        player.play()
        wait(for: [skipped], timeout: 8)
        subscription.cancel()
        XCTAssertFalse(skip.canSkip)
    }

    @MainActor private func makeController() -> (PlayerViewController, TestPlayer) {
        let model = PlayerViewModel(playerService: TestPlayerService(), sessionService: TestSessionService(), downloadService: TestDownloadService())
        let controller = PlayerViewController(viewModel: model)
        let player = TestPlayer()
        controller.playerView = player
        let series = Series(id: 1, title: "Test", playlist: [PlaylistItem(id: "one", video: [.fullHd: URL(string: "https://example.com/video.m3u8")!], openingRange: 10..<30, endingRange: 100..<115)])
        model.bind(router: PlayerRouter(view: controller), series: series, userID: nil, episode: nil)
        controller.loadViewIfNeeded()
        return (controller, player)
    }
}

private final class TestPlayer: UIView, Player {
    let time = CurrentValueSubject<Double, Never>(0)
    let playing = CurrentValueSubject<Bool, Never>(false)
    let ended = PassthroughSubject<Void, Never>()
    var playerLayer: AVPlayerLayer? { nil }
    var duration: Double? { 120 }
    var isPlaying = false
    var seeks: [Double] = []
    var playCount = 0
    func setVideo(url: URL) -> AnyPublisher<Double?, Error> { Just<Double?>(120).setFailureType(to: Error.self).eraseToAnyPublisher() }
    func set(time: Double) { seek(to: time) { _ in } }
    func seek(to time: Double, completion: @escaping (Bool) -> Void) {
        seeks.append(time)
        self.time.send(time)
        completion(true)
    }
    func set(rate: Double) {}
    func play() { isPlaying = true; playCount += 1; playing.send(true) }
    func pause() { isPlaying = false; playing.send(false) }
    func togglePlay() { isPlaying ? pause() : play() }
    func toogleVideoGravity() {}
    func enterBackground() {}
    func enterForeground() {}
    func getCurrentTime() -> AnyPublisher<Double, Never> { time.eraseToAnyPublisher() }
    func getPlayChanges() -> AnyPublisher<Bool, Never> { playing.eraseToAnyPublisher() }
    func getStatusSequence() -> AnyPublisher<PlayerStatus, Never> { Just(.pause).eraseToAnyPublisher() }
    func getBufferTime() -> AnyPublisher<ClosedRange<Double>?, Never> { Just<ClosedRange<Double>?>(nil).eraseToAnyPublisher() }
    func getEndEvents() -> AnyPublisher<Void, Never> { ended.eraseToAnyPublisher() }
    func getErrors() -> AnyPublisher<Error, Never> { Empty().eraseToAnyPublisher() }
}
