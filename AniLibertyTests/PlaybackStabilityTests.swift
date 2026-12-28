import XCTest
import AVFoundation
import Combine
@testable import AniLiberty

final class PlaybackStabilityTests: XCTestCase {
    func testExplicitPlayRecoversWhenInterruptionEndNeverArrives() {
        var intent = PlaybackIntent()
        intent.play()
        intent.routeDisconnected()
        intent.interruptionBegan()
        XCTAssertFalse(intent.canPlay)
        intent.play()
        XCTAssertFalse(intent.isInterrupted)
        XCTAssertTrue(intent.canPlay)
    }

    func testExplicitPlayCannotBypassUnavailableMediaServices() {
        var intent = PlaybackIntent()
        intent.interruptionBegan()
        intent.mediaServicesLost()
        intent.play()
        XCTAssertFalse(intent.canPlay)
    }

    func testRejectedActivationRequiresAnotherPlayCommand() {
        var intent = PlaybackIntent()
        intent.play()
        intent.activationFailed()
        XCTAssertTrue(intent.wantsPlayback)
        XCTAssertFalse(intent.canPlay)
        intent.play()
        XCTAssertTrue(intent.canPlay)
    }

    @MainActor func testPlaybackAudioSessionCanActivateAndReactivate() throws {
        let session = AVAudioSession.sharedInstance()
        let category = session.category
        let mode = session.mode
        let options = session.categoryOptions
        defer {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(category, mode: mode, options: options)
        }
        let manager = PlayerNowPlayingManager()
        try manager.activateAudioSession()
        XCTAssertEqual(session.category, .playback)
        XCTAssertEqual(session.mode, .moviePlayback)
        try session.setActive(false)
        try manager.activateAudioSession()
    }

    func testManualPauseDuringInterruptionCancelsResume() {
        var intent = PlaybackIntent()
        intent.play()
        intent.interruptionBegan()
        XCTAssertFalse(intent.canPlay)
        intent.pause()
        intent.interruptionEnded(shouldResume: true)
        XCTAssertFalse(intent.canPlay)
        XCTAssertFalse(intent.wantsPlayback)
    }
    func testInterruptionPreservesIntentWhileActuallyPaused() {
        var intent = PlaybackIntent()
        intent.play()
        intent.interruptionBegan()
        intent.interruptionBegan()
        XCTAssertTrue(intent.wantsPlayback)
        intent.interruptionEnded(shouldResume: true)
        XCTAssertTrue(intent.canPlay)
    }
    func testInterruptionWithoutPermissionWaitsForUser() {
        var intent = PlaybackIntent()
        intent.play()
        intent.interruptionBegan()
        intent.interruptionEnded(shouldResume: false)
        XCTAssertFalse(intent.canPlay)
        intent.play()
        XCTAssertTrue(intent.canPlay)
    }
    func testRouteAppearanceCannotResumeAndExplicitPlayCan() {
        var intent = PlaybackIntent()
        intent.play()
        intent.routeDisconnected()
        XCTAssertFalse(intent.canPlay)
        XCTAssertTrue(intent.wantsPlayback)
        intent.play()
        XCTAssertTrue(intent.canPlay)
    }
    func testMediaResetRequiresFreshUserAction() {
        var intent = PlaybackIntent()
        intent.play()
        intent.mediaServicesLost()
        XCTAssertFalse(intent.canPlay)
        intent.mediaServicesReset()
        XCTAssertFalse(intent.canPlay)
        intent.play()
        XCTAssertTrue(intent.canPlay)
    }
    func testTimesRejectNaNInfinityAndClampSeek() {
        XCTAssertNil(PlaybackTime.position(.nan, duration: 10))
        XCTAssertNil(PlaybackTime.position(.infinity, duration: nil))
        XCTAssertNil(PlaybackTime.duration(.nan))
        XCTAssertNil(PlaybackTime.duration(0))
        XCTAssertEqual(PlaybackTime.position(-15, duration: 10), 0)
        XCTAssertEqual(PlaybackTime.position(25, duration: 10), 10)
        XCTAssertEqual(PlaybackTime.position(15, duration: nil), 15)
    }
    @MainActor func testNoEstimatedSkipsForUnmarkedOrInvalidCredits() throws {
        let skip = SkipViewModel()
        skip.set(mode: .automatic)
        skip.skipHandler = { _ in XCTFail("Unmarked scenes must not be skipped") }
        let json = #"{"id":"one","duration":1370,"opening":{"start":66,"stop":156},"ending":{"start":null,"stop":null}}"#
        let episode = try JSONDecoder().decode(PlaylistItem.self, from: Data(json.utf8))
        skip.set(item: PlayItem(index: 0, value: episode, startTime: 0, quality: .sd, itemsCount: 1))
        skip.update(time: 66)
        XCTAssertTrue(skip.canSkip)
        for time in [156.0, 1280, 1340, 1369.9] {
            skip.update(time: time)
            XCTAssertFalse(skip.canSkip)
            XCTAssertEqual(skip.autoSkipTimeLeft, 0)
            skip.skip()
        }
        let malformed = #"{"id":"two","opening":{"start":-1,"stop":15},"ending":{"start":90,"stop":80}}"#
        let invalid = try JSONDecoder().decode(PlaylistItem.self, from: Data(malformed.utf8))
        XCTAssertNil(invalid.openingRange)
        XCTAssertNil(invalid.endingRange)
    }

    @MainActor func testInvalidTimesDoNotReachSkipIntegerConversion() {
        let skip = SkipViewModel()
        skip.update(time: .nan)
        skip.update(time: .infinity)
        skip.update(time: Double(Int.max))
        XCTAssertFalse(skip.canSkip)
    }
    @MainActor func testEndEventOnlyOnceAndOldItemCannotEndNewVideo() {
        let player = DefaultPlayerView()
        let url = URL(fileURLWithPath: "/nonexistent/test.mp4")
        _ = player.setVideo(url: url)
        let oldItem = player.playerLayer!.player!.currentItem!
        var ended = 0
        let subscription = player.getEndEvents().sink { ended += 1 }
        let event = AVPlayerItem.didPlayToEndTimeNotification
        NotificationCenter.default.post(name: event, object: oldItem)
        NotificationCenter.default.post(name: event, object: oldItem)
        // Delivery is scheduled on main; fulfilled after all notifications are consumed.
        let checked = expectation(description: "end events")
        DispatchQueue.main.async {
            XCTAssertEqual(ended, 1)
            _ = player.setVideo(url: url)
            NotificationCenter.default.post(name: event, object: oldItem)
            DispatchQueue.main.async {
                XCTAssertEqual(ended, 1)
                withExtendedLifetime(subscription) {}
                checked.fulfill()
            }
        }
        wait(for: [checked], timeout: 3)
    }
    @MainActor func testCancelledSeekReportsFailureAndNewItemKeepsItsState() {
        let player = DefaultPlayerView()
        _ = player.setVideo(url: URL(fileURLWithPath: "/nonexistent/one.mp4"))
        var result: Bool?
        player.seek(to: 15) { result = $0 }
        _ = player.setVideo(url: URL(fileURLWithPath: "/nonexistent/two.mp4"))
        XCTAssertEqual(result, false)
        XCTAssertNil(player.duration)
    }
    @MainActor func testReplacingAssetCancelsOldMetadataDelivery() async {
        let player = DefaultPlayerView()
        let old = expectation(description: "old metadata cancelled")
        let failed = expectation(description: "new missing asset fails")
        let first = player.setVideo(url: URL(fileURLWithPath: "/nonexistent/one.mp4"))
            .sink(receiveCompletion: { completion in
                if case .failure(let error) = completion {
                    XCTAssertTrue(error is CancellationError)
                    old.fulfill()
                }
            }, receiveValue: { _ in XCTFail("stale metadata") })
        let second = player.setVideo(url: URL(fileURLWithPath: "/nonexistent/two.mp4"))
            .sink(receiveCompletion: { completion in
                if case .failure = completion { failed.fulfill() }
            }, receiveValue: { _ in XCTFail("missing asset loaded") })
        await fulfillment(of: [old, failed], timeout: 5)
        XCTAssertNil(player.duration)
        withExtendedLifetime([first, second]) {}
    }
    @MainActor func testLocalAssetMetadataLoadsWithoutStartingPlayback() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        var data = Data()
        func append(_ text: String) { data.append(Data(text.utf8)) }
        func integer<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        append("RIFF"); integer(UInt32(36 + 16_000)); append("WAVEfmt ")
        integer(UInt32(16)); integer(UInt16(1)); integer(UInt16(1))
        integer(UInt32(8_000)); integer(UInt32(16_000)); integer(UInt16(2)); integer(UInt16(16))
        append("data"); integer(UInt32(16_000)); data.append(Data(repeating: 0, count: 16_000))
        try data.write(to: url)
        let player = DefaultPlayerView()
        let loaded = expectation(description: "valid local asset metadata")
        let subscription = player.setVideo(url: url).sink(receiveCompletion: { completion in
            if case .failure(let error) = completion { XCTFail("Unexpected error: \(error)"); loaded.fulfill() }
        }, receiveValue: { duration in
            XCTAssertEqual(duration ?? 0, 1, accuracy: 0.01)
            loaded.fulfill()
        })
        await fulfillment(of: [loaded], timeout: 5)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.duration ?? 0, 1, accuracy: 0.01)
        withExtendedLifetime(subscription) {}
    }

    @MainActor func testThirtyPlayerInstancesReleaseObserversAndTasks() {
        for _ in 0..<30 {
            weak var released: DefaultPlayerView?
            autoreleasepool {
                var player: DefaultPlayerView? = DefaultPlayerView()
                released = player
                _ = player?.setVideo(url: URL(fileURLWithPath: "/nonexistent/lifetime.mp4"))
                player = nil
            }
            XCTAssertNil(released)
        }
    }
}
