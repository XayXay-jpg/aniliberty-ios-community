import XCTest
import UIKit
import Combine
@testable import AniLiberty

final class PlayerViewModelStabilityTests: XCTestCase {
    @MainActor func testUnknownDurationDoesNotEndEpisodeAtZeroOrAdvanceDuringProgress() {
        let (model, service) = makeModel()
        model.update(time: 0)
        model.update(time: 10)
        model.update(time: .nan)
        XCTAssertEqual(model.playItem?.index, 0)
        model.save()
        XCTAssertEqual(service.saved.last?.time, 10)
        XCTAssertEqual(service.saved.last?.isWatched, false)
    }
    @MainActor func testEndEventAdvancesExactlyOneEpisode() {
        let (model, service) = makeModel()
        XCTAssertTrue(model.playbackEnded())
        XCTAssertEqual(model.playItem?.index, 1)
        XCTAssertTrue(service.saved.contains { $0.episodeID == "one" && $0.isWatched })
        XCTAssertFalse(model.playbackEnded())
        XCTAssertEqual(model.playItem?.index, 1)
    }
    @MainActor func testAutoPlayDisabledAndRepeatedEndDoesNotSaveTwice() {
        let (model, service) = makeModel(autoPlay: false)
        XCTAssertFalse(model.playbackEnded())
        XCTAssertEqual(model.playItem?.index, 0)
        let count = service.saved.count
        XCTAssertFalse(model.playbackEnded())
        XCTAssertEqual(service.saved.count, count)
    }
    @MainActor func testActualAssetDurationControlsWatchedThreshold() {
        let (model, service) = makeModel()
        model.setPlaybackDuration(100)
        model.update(time: 95)
        model.save()
        XCTAssertEqual(service.saved.last?.isWatched, true)
        XCTAssertEqual(service.saved.last?.time, 99)
    }
    @MainActor func testChangingEpisodeSavesPreviousProgress() {
        let (model, service) = makeModel()
        model.update(time: 20)
        model.selectNext()
        XCTAssertEqual(service.saved.last?.episodeID, "one")
        XCTAssertEqual(service.saved.last?.time, 20)
    }
    @MainActor func testOfflineFailureIdentifiesBothSeriesAndEpisode() {
        let downloads = TestDownloadService()
        downloads.localURL = URL(fileURLWithPath: "/tmp/one.movpkg")
        let (model, _) = makeModel(downloads: downloads)
        model.markCurrentAssetUnavailable(CocoaError(.fileReadCorruptFile))
        XCTAssertEqual(downloads.invalidatedSeriesID, 1)
        XCTAssertEqual(downloads.invalidatedEpisodeID, "one")
    }

    @MainActor private func makeModel(autoPlay: Bool = true, downloads: TestDownloadService = TestDownloadService()) -> (PlayerViewModel, TestPlayerService) {
        let service = TestPlayerService()
        service.settings.autoPlay = autoPlay
        let model = PlayerViewModel(playerService: service, sessionService: TestSessionService(), downloadService: downloads)
        let series = Series(id: 1, title: "Test", playlist: [PlaylistItem(id: "one"), PlaylistItem(id: "two")])
        let router = PlayerRouter(view: UIViewController())
        model.bind(router: router, series: series, userID: nil, episode: nil)
        return (model, service)
    }
}

final class TestPlayerService: PlayerService {
    var settings = PlayerSettings()
    var saved: [TimeCodeData] = []
    func fetchSettings() -> PlayerSettings { settings }
    func update(settings: PlayerSettings) { self.settings = settings }
    func observeSettings() -> AnyPublisher<PlayerSettings, Never> { Just(settings).eraseToAnyPublisher() }
    func observeHistoryUpdates() -> AnyPublisher<HistoryUpdates, Never> { Empty().eraseToAnyPublisher() }
    func fetchSeriesHistory() -> AnyPublisher<[Series], Never> { Just([]).eraseToAnyPublisher() }
    func removeHistory(for series: Series) {}
    func getActiveEpisodeID(for series: Series) -> String? { nil }
    func setActiveEpisodeID(_ episodeID: String, for series: Series) {}
    func observeTimecodesUpdates() -> AnyPublisher<TimeCodeUpdates, Never> { Empty().eraseToAnyPublisher() }
    func getTimeCode(userID: Int?, episodeID: String) -> TimeCodeData? { nil }
    func getTimeCodes(userID: Int?, episodeIDs: [String]) -> AnyPublisher<[String: TimeCodeData], Never> { Just([:]).eraseToAnyPublisher() }
    func syncTimeCodes(userID: Int?) -> AnyPublisher<Void, Error> { Just(()).setFailureType(to: Error.self).eraseToAnyPublisher() }
    func set(timeCodes: [TimeCodeData], series: Series, userID: Int?) { saved.append(contentsOf: timeCodes) }
}

final class TestDownloadService: HLSDownloadService {
    var backgroundSessionCompletionHandler: (() -> Void)?
    func state(for episodeID: String) -> HLSDownloadState { .notDownloaded }
    func state(for episodeID: String, seriesID: Int?) -> HLSDownloadState { state(for: episodeID) }
    func observeState(for episodeID: String, seriesID: Int?) -> AnyPublisher<HLSDownloadState, Never> { observeState(for: episodeID) }
    func cancel(seriesID: Int, episodeID: String) { cancel(episodeID: episodeID) }
    func delete(seriesID: Int, episodeID: String) { delete(episodeID: episodeID) }
    func localAssetURL(for episodeID: String, seriesID: Int?) -> URL? { localAssetURL(for: episodeID) }
    func observeState(for episodeID: String) -> AnyPublisher<HLSDownloadState, Never> { Just(.notDownloaded).eraseToAnyPublisher() }
    func observeAllItems() -> AnyPublisher<[OfflineEpisodeItem], Never> { Just([]).eraseToAnyPublisher() }
    func observeGroupedDownloads() -> AnyPublisher<[DownloadedSeriesGroup], Never> { Just([]).eraseToAnyPublisher() }
    func download(episode: PlaylistItem, series: Series, preferredQuality: VideoQuality) -> AnyPublisher<Void, AppError> { Just(()).setFailureType(to: AppError.self).eraseToAnyPublisher() }
    func downloadAll(series: Series, preferredQuality: VideoQuality) -> AnyPublisher<Void, AppError> { Just(()).setFailureType(to: AppError.self).eraseToAnyPublisher() }
    func cancel(episodeID: String) {}
    func cancelAll(seriesID: Int) {}
    func delete(episodeID: String) {}
    func deleteAll(seriesID: Int) {}
    var localURL: URL?
    var invalidatedSeriesID: Int?
    var invalidatedEpisodeID: String?
    func markAssetUnavailable(episodeID: String, seriesID: Int?, message: String) {
        invalidatedSeriesID = seriesID
        invalidatedEpisodeID = episodeID
    }
    func localAssetURL(for episodeID: String) -> URL? { localURL }
    func allDownloadedItems() -> [OfflineEpisodeItem] { [] }
    func totalDiskUsage() -> Int64 { 0 }
}

final class TestSessionService: SessionService {
    func fetchState() -> AnyPublisher<SessionState, Never> { Just(.guest).eraseToAnyPublisher() }
    func signIn(login: String, password: String) -> AnyPublisher<User, Error> { Empty().eraseToAnyPublisher() }
    func signIn(with data: AuthProviderData) -> AnyPublisher<User, Error> { Empty().eraseToAnyPublisher() }
    func getDataFor(provider: AuthProvider) -> AnyPublisher<AuthProviderData, Error> { Empty().eraseToAnyPublisher() }
    func fetchUser() -> AnyPublisher<User, Error> { Empty().eraseToAnyPublisher() }
    func accept(otp code: String) -> AnyPublisher<Void, Error> { Empty().eraseToAnyPublisher() }
    func forceLogout() {}
    func logout() {}
    func forgetPassword(email: String) -> AnyPublisher<Void, Error> { Empty().eraseToAnyPublisher() }
    func resetPassword(token: String, password: String) -> AnyPublisher<Void, Error> { Empty().eraseToAnyPublisher() }
}
