import XCTest
@testable import AniLiberty

final class StreamRecoveryTests: XCTestCase {
    private var recovery = StreamRecovery()

    private func prepare(_ now: Double, _ position: Double, end: Double? = 20,
                         rate: Double = 1, stalled: Double = 0) -> Bool {
        recovery.shouldPrepare(now: now, position: position, duration: 60, end: end,
                               rate: rate, stalledFor: stalled)
    }

    func testSatisfiedToSatisfiedChangeDetectsDrainingBufferWhileTimeAdvances() {
        recovery.pathChanged(available: true, now: 0)
        XCTAssertFalse(prepare(0, 5))
        recovery.pathChanged(available: true, now: 1)
        XCTAssertFalse(prepare(2, 7))
        XCTAssertTrue(prepare(3, 8))
        XCTAssertFalse(prepare(4, 9, end: 25))
    }

    func testHealthyBufferAndEndOfEpisodeDoNotReconnect() {
        recovery.pathChanged(available: true, now: 0)
        recovery.pathChanged(available: true, now: 1)
        for t in 1...58 {
            let time = Double(t)
            XCTAssertFalse(prepare(time, time, end: min(60, time + 7)))
        }
        XCTAssertFalse(prepare(70, 59, end: 60, stalled: 8))
        XCTAssertFalse(prepare(71, 59.9, end: nil, stalled: 9))
    }

    func testOfflineAndRetryLimit() {
        recovery.pathChanged(available: false, now: 0)
        XCTAssertFalse(prepare(10, 20, end: nil, stalled: 10))
        recovery.pathChanged(available: true, now: 11)
        XCTAssertFalse(prepare(11, 20, end: nil, stalled: 11))
        XCTAssertTrue(prepare(12, 20, end: nil, stalled: 12))
        recovery.attempted(now: 12)
        XCTAssertFalse(prepare(13, 20, end: nil, stalled: 13))
        XCTAssertTrue(prepare(17, 20, end: nil, stalled: 17))
        recovery.attempted(now: 17)
        XCTAssertFalse(prepare(30, 20, end: nil, stalled: 30))
        XCTAssertFalse(prepare(31, 20, end: 23))
        XCTAssertFalse(prepare(32, 21, end: 28))
        XCTAssertTrue(prepare(36, 25, end: 28))
    }

    func testUnreportedRouteChangeAndSeekReset() {
        XCTAssertFalse(prepare(0, 2, rate: 2))
        XCTAssertFalse(prepare(5, 12, rate: 2))
        XCTAssertTrue(prepare(7, 16, rate: 2))
        recovery.resetBuffer()
        XCTAssertFalse(prepare(8, 40, end: nil))
        XCTAssertTrue(prepare(12, 40, end: nil, stalled: 4))
    }
}
