import Combine
import XCTest
@testable import AniLiberty

final class OfflineLaunchTests: XCTestCase {
    @MainActor func testLaunchWaitsForPathAndDoesNotRedirectAgain() {
        for offline in [true, false] {
            let connectivity = AppConnectivity(monitor: nil)
            var tabs = [MenuItemType]()
            let subscription = connectivity.initialTab.sink { tabs.append($0) }
            XCTAssertTrue(tabs.isEmpty)
            connectivity.setOffline(offline)
            connectivity.setOffline(!offline)
            XCTAssertEqual(tabs, [offline ? .downloads : .feed])
            subscription.cancel()
        }
    }

    @MainActor func testRequestFailureHandlesNoInternetButPreservesServerErrors() {
        let connectivity = AppConnectivity(monitor: nil)
        var states = [Bool]()
        let subscription = connectivity.offlineChanges.sink { states.append($0) }
        connectivity.setOffline(false)
        XCTAssertFalse(connectivity.handleFeedFailure(AppError.network(statusCode: 503)))
        XCTAssertFalse(connectivity.handleFeedFailure(URLError(.cancelled)))
        XCTAssertFalse(connectivity.handleFeedFailure(URLError(.serverCertificateUntrusted)))
        XCTAssertTrue(connectivity.handleFeedFailure(URLError(.notConnectedToInternet)))
        XCTAssertTrue(connectivity.handleFeedFailure(AppError.other(error: URLError(.dnsLookupFailed))))
        connectivity.setOffline(false)
        XCTAssertEqual(states, [false, true, false])
        subscription.cancel()
    }

    @MainActor func testDownloadsIndicatesOfflineModeEvenWithEmptyLibrary() {
        let view = DownloadsViewController(downloadService: TestDownloadService())
        view.loadViewIfNeeded()
        view.setOffline(true)
        XCTAssertEqual(view.navigationItem.prompt, "Офлайн-режим")
        XCTAssertNil(view.presentedViewController)
        view.setOffline(false)
        XCTAssertNil(view.navigationItem.prompt)
    }
}
