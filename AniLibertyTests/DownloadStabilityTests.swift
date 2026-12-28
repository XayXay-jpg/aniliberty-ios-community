import XCTest
import Combine
@testable import AniLiberty

final class DownloadStabilityTests: XCTestCase {
    private var subscriptions = Set<AnyCancellable>()

    func testBatchActuallySubscribesSkipsDuplicatesAndActiveDownloads() {
        let episodes = ["new", "new", "active", "complete", "failed"].map { PlaylistItem(id: $0) }
        var started = [String]()
        let publisher = HLSDownloadBatch.enqueue(episodes, state: { id in
            if id == "active" { return .downloading(progress: 0.3) }
            if id == "complete" { return .completed }
            if id == "failed" { return .failed(message: "retry") }
            return .notDownloaded
        }, start: { item in
            Deferred {
                started.append(item.id)
                return Just(()).setFailureType(to: AppError.self)
            }.eraseToAnyPublisher()
        })
        XCTAssertTrue(started.isEmpty)
        var results = 0
        publisher.sink(receiveCompletion: { _ in }, receiveValue: { results += 1 }).store(in: &subscriptions)
        XCTAssertEqual(started, ["new", "failed"])
        XCTAssertEqual(results, 1)
    }
    func testBatchPropagatesErrorAndDoesNotEnqueueRemainingEpisodes() {
        var started = [String]()
        var failed = false
        HLSDownloadBatch.enqueue([PlaylistItem(id: "first"), PlaylistItem(id: "second")], state: { _ in .notDownloaded }) { item in
            started.append(item.id)
            return Fail(error: AppError.plain(message: "no space")).eraseToAnyPublisher()
        }.sink(receiveCompletion: { if case .failure = $0 { failed = true } }, receiveValue: { XCTFail("unexpected success") })
            .store(in: &subscriptions)
        XCTAssertTrue(failed)
        XCTAssertEqual(started, ["first"])
    }
    func testBatchCancellationCancelsCurrentOperation() {
        let pending = PassthroughSubject<Void, AppError>()
        var cancelled = false
        let subscription = HLSDownloadBatch.enqueue([PlaylistItem(id: "first")], state: { _ in .notDownloaded }) { _ in
            pending.handleEvents(receiveCancel: { cancelled = true }).eraseToAnyPublisher()
        }.sink(receiveCompletion: { _ in }, receiveValue: { _ in })
        subscription.cancel()
        XCTAssertTrue(cancelled)
    }
    func testSkipRangesRoundTripAndLegacyStopKeys() throws {
        let json = #"{"id":"ep","opening":{"start":0,"stop":90},"ending":{"start":1300,"stop":1390}}"#
        for text in [json, json.replacingOccurrences(of: "stop", with: "ending")] {
            let item = try JSONDecoder().decode(PlaylistItem.self, from: Data(text.utf8))
            let encoded = try JSONEncoder().encode(item)
            XCTAssertTrue(String(decoding: encoded, as: UTF8.self).contains(#""stop""#))
            let restored = try JSONDecoder().decode(PlaylistItem.self, from: encoded)
            XCTAssertEqual(restored.openingRange, 0..<90)
            XCTAssertEqual(restored.endingRange, 1300..<1390)
        }
    }

    @MainActor func testLegacyIndexAndMissingAssetRestore() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = root.appendingPathComponent("OfflineEpisodes")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let existing = item(id: "legacy", path: "episode_legacy.movpkg")
        let missing = item(id: "missing", path: "episode_missing.movpkg")
        try FileManager.default.createDirectory(at: base.appendingPathComponent(existing.relativePath), withIntermediateDirectories: true)
        // Encode the old schema with no assetLocation key.
        let encoded = try JSONEncoder().encode([existing.episodeID: existing, missing.episodeID: missing])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: [String: Any]])
        for key in Array(json.keys) { json[key]?.removeValue(forKey: "assetLocation") }
        let data = try JSONSerialization.data(withJSONObject: json)
        try data.write(to: base.appendingPathComponent("offline_index.json"))
        let restored = HLSDownloadStorage(baseDirectory: base, homeDirectory: root)
        XCTAssertEqual(restored.getItem(for: "legacy")?.assetLocation, .legacyApplicationSupport)
        XCTAssertNotNil(restored.localAssetURL(for: "legacy"))
        XCTAssertNil(restored.localAssetURL(for: "missing"))
        let migrated = expectation(description: "timings updated")
        let episode = PlaylistItem(id: "legacy", openingRange: 0..<90, endingRange: 1230..<1320, duration: 1350)
        restored.restoreMissingTimings(from: Series(id: 1, title: "Test", playlist: [episode])) { migrated.fulfill() }
        await fulfillment(of: [migrated], timeout: 3)
        let reopened = HLSDownloadStorage(baseDirectory: base, homeDirectory: root)
        let url = try XCTUnwrap(reopened.localAssetURL(for: "legacy"))
        let local = try XCTUnwrap(reopened.getItem(for: "legacy")?.playlistItem(localURL: url))
        XCTAssertEqual(local.openingRange, episode.openingRange)
        XCTAssertEqual(local.endingRange, episode.endingRange)
        XCTAssertEqual(local.duration, episode.duration)
        XCTAssertEqual(local.video[.fullHd], url)
        if case .failed = restored.getItem(for: "missing")?.state {} else { XCTFail("missing file marked completed") }
    }
    @MainActor func testSystemPackageStaysAtSystemLocationAcrossSaveRestoreDelete() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = root.appendingPathComponent("OfflineEpisodes")
        let location = root.appendingPathComponent("Library/com.apple.UserManagedAssets/asset.movpkg")
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        let storage = HLSDownloadStorage(baseDirectory: base, homeDirectory: root)
        let relative = try storage.systemRelativePath(for: location)
        let downloaded = item(id: "system", path: relative, location: .systemHome)
        let saved = expectation(description: "index saved")
        storage.save(item: downloaded) { error in XCTAssertNil(error); saved.fulfill() }
        await fulfillment(of: [saved], timeout: 3)
        XCTAssertEqual(storage.localAssetURL(for: "system")?.standardizedFileURL, location.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: location.path))
        let restored = HLSDownloadStorage(baseDirectory: base, homeDirectory: root)
        XCTAssertNotNil(restored.localAssetURL(for: "system"))
        let deleted = expectation(description: "package deleted")
        restored.remove(episodeID: "system") { error in XCTAssertNil(error); deleted.fulfill() }
        await fulfillment(of: [deleted], timeout: 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.path))
        XCTAssertNil(restored.getItem(for: "system"))
    }
    @MainActor func testSameEpisodeIDInDifferentSeriesSurvivesSaveRestoreAndScopedDelete() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = root.appendingPathComponent("OfflineEpisodes")
        let storage = HLSDownloadStorage(baseDirectory: base, homeDirectory: root)
        for seriesID in [1, 2] {
            let path = storage.relativePath(seriesID: seriesID, episodeID: "shared")
            try FileManager.default.createDirectory(at: base.appendingPathComponent(path), withIntermediateDirectories: true)
            let downloaded = item(id: "shared", path: path, seriesID: seriesID)
            let saved = expectation(description: "series \(seriesID) saved")
            storage.save(item: downloaded) { error in XCTAssertNil(error); saved.fulfill() }
            await fulfillment(of: [saved], timeout: 3)
        }
        let restored = HLSDownloadStorage(baseDirectory: base, homeDirectory: root)
        XCTAssertEqual(restored.getAllItems().count, 2)
        XCTAssertNotNil(restored.localAssetURL(seriesID: 1, episodeID: "shared"))
        XCTAssertNotNil(restored.localAssetURL(seriesID: 2, episodeID: "shared"))
        let unrelated = expectation(description: "unrelated series leaves both items intact")
        restored.remove(episodeID: "shared", seriesID: 3) { error in XCTAssertNil(error); unrelated.fulfill() }
        await fulfillment(of: [unrelated], timeout: 3)
        XCTAssertEqual(restored.getAllItems().count, 2)
        let deleted = expectation(description: "only series 1 deleted")
        restored.remove(episodeID: "shared", seriesID: 1) { error in XCTAssertNil(error); deleted.fulfill() }
        await fulfillment(of: [deleted], timeout: 3)
        XCTAssertNil(restored.getItem(for: 1, episodeID: "shared"))
        XCTAssertNotNil(restored.localAssetURL(seriesID: 2, episodeID: "shared"))
        XCTAssertEqual(restored.getAllItems().count, 1)
    }
    func testIndexCannotEscapeItsRoots() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = HLSDownloadStorage(baseDirectory: root.appendingPathComponent("OfflineEpisodes"), homeDirectory: root)
        XCTAssertNil(storage.assetURL(for: item(id: "escape", path: "../outside.movpkg")))
        XCTAssertNil(storage.assetURL(for: item(id: "absolute", path: "/tmp/outside.movpkg")))
        XCTAssertNil(storage.assetURL(for: item(id: "index", path: "offline_index.json")))
        XCTAssertNil(storage.assetURL(for: item(id: "arbitrary", path: "Documents/private.movpkg", location: .systemHome)))
    }
    func testUnreadableIndexIsNotDeletedAtStartup() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = root.appendingPathComponent("OfflineEpisodes")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let url = base.appendingPathComponent("offline_index.json")
        let original = Data("broken index".utf8)
        try original.write(to: url)
        let storage = HLSDownloadStorage(baseDirectory: base, homeDirectory: root)
        XCTAssertTrue(storage.getAllItems().isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }
    @MainActor func testUnavailablePackageRemainsUnavailableAfterRestart() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = root.appendingPathComponent("OfflineEpisodes")
        let storage = HLSDownloadStorage(baseDirectory: base, homeDirectory: root)
        var failed = item(id: "broken", path: "episode_broken.movpkg")
        try FileManager.default.createDirectory(at: base.appendingPathComponent(failed.relativePath), withIntermediateDirectories: true)
        failed.state = .failed(message: "unplayable")
        let saved = expectation(description: "unavailable state persisted")
        storage.save(item: failed) { error in XCTAssertNil(error); saved.fulfill() }
        await fulfillment(of: [saved], timeout: 3)
        let restored = HLSDownloadStorage(baseDirectory: base, homeDirectory: root)
        XCTAssertNil(restored.localAssetURL(for: "broken"))
        if case .failed = restored.getItem(for: "broken")?.state {} else { XCTFail("unavailable package restored as completed") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.appendingPathComponent(failed.relativePath).path))
    }
    @MainActor func testAVFoundationRelativeLocationPreservesEscapedPackageName() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let base = root.appendingPathComponent("OfflineEpisodes")
        let path = "Library/com.apple.UserManagedAssets.ABC/%D0%90%20-%20Episode_123.movpkg"
        let package = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: package.appendingPathComponent("segment.ts"))

        let storage = HLSDownloadStorage(baseDirectory: base, homeDirectory: root)
        let systemBase = URL(fileURLWithPath: "/.nofollow" + root.path, isDirectory: true)
        let location = URL(fileURLWithPath: path, isDirectory: true, relativeTo: systemBase)
        let relative = try storage.systemRelativePath(for: location)
        XCTAssertEqual(relative, path)
        XCTAssertEqual(try storage.systemPackageInfo(at: location).sizeBytes, 3)
        let saved = expectation(description: "saved system location")
        storage.save(item: item(id: "escaped", path: relative, location: .systemHome)) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        await fulfillment(of: [saved], timeout: 3)
        let restored = HLSDownloadStorage(baseDirectory: base, homeDirectory: root)
        let local = try XCTUnwrap(restored.localAssetURL(for: "escaped"))
        XCTAssertEqual(local.path, package.path)
        XCTAssertEqual(restored.calculateSizeOnDisk(for: local), 3)
        let discarded = expectation(description: "indexed asset protected")
        storage.discardSystemAsset(at: location) { discarded.fulfill() }
        await fulfillment(of: [discarded], timeout: 3)
        XCTAssertNotNil(restored.localAssetURL(for: "escaped"))
    }

    func testSystemLocationRejectsOutsideLibraryAndSymlinkEscape() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = HLSDownloadStorage(baseDirectory: root.appendingPathComponent("OfflineEpisodes"), homeDirectory: root)
        let library = root.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let other = root.appendingPathComponent("Documents/other.movpkg")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let link = library.appendingPathComponent("linked.movpkg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        for path in [other.path, link.path, root.path + "-other/Library/a.movpkg", library.path + "/wrong.txt"] {
            XCTAssertThrowsError(try storage.systemRelativePath(for: URL(fileURLWithPath: "/.nofollow" + path)))
        }
    }

    func testDownloadQualityPrefersValidHTTPSAndSkipsBrokenLinks() throws {
        let hd = try XCTUnwrap(URL(string: "https://example.org/hd.m3u8?key=1"))
        let sd = try XCTUnwrap(URL(string: "https://example.org/sd.m3u8"))
        let item = PlaylistItem(id: "test", video: [.fullHd: URL(fileURLWithPath: "/tmp/video"), .hd: hd, .sd: sd])
        XCTAssertEqual(item.downloadQuality(preferred: .sd), .sd)
        XCTAssertEqual(item.downloadQuality(preferred: .fullHd), .hd)
        let invalid = PlaylistItem(id: "bad", video: [
            .hd: try XCTUnwrap(URL(string: "http://example.org/video")),
            .sd: try XCTUnwrap(URL(string: "https:/no-host"))
        ])
        XCTAssertNil(invalid.downloadQuality(preferred: .hd))
    }

    func testBackgroundTaskReadsLegacyMetadata() throws {
        let data = Data(#"{"episodeID":"e1","seriesID":18,"seriesTitle":"Test","episodeTitle":"One","quality":"HD","relativePath":"old.movpkg"}"#.utf8)
        let task = try JSONDecoder().decode(HLSDownloadServiceImp.TaskContext.self, from: data)
        XCTAssertEqual(task.storageKey, HLSDownloadStorage.itemKey(seriesID: 18, episodeID: "e1"))
        XCTAssertEqual(task.quality, "HD")
    }

    func testMissingAndEmptySystemPackagesCannotComplete() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = HLSDownloadStorage(baseDirectory: root.appendingPathComponent("OfflineEpisodes"), homeDirectory: root)
        let url = root.appendingPathComponent("Library/empty.movpkg")
        XCTAssertThrowsError(try storage.systemPackageInfo(at: url))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        XCTAssertThrowsError(try storage.systemPackageInfo(at: url))
    }

    @MainActor func testFailedDownloadDiscardsOnlyUnindexedPackage() async throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = HLSDownloadStorage(baseDirectory: root.appendingPathComponent("OfflineEpisodes"), homeDirectory: root)
        let path = "Library/com.apple.UserManagedAssets.ABC/incomplete.movpkg"
        let package = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        let discarded = expectation(description: "partial download discarded")
        storage.discardSystemAsset(at: URL(fileURLWithPath: "/.nofollow" + package.path)) { discarded.fulfill() }
        await fulfillment(of: [discarded], timeout: 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: package.path))
    }

    private func temporaryRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func item(id: String, path: String, location: OfflineAssetLocation = .legacyApplicationSupport, seriesID: Int = 1) -> OfflineEpisodeItem {
        OfflineEpisodeItem(episodeID: id, seriesID: seriesID, seriesTitle: "Test", episodeTitle: id, ordinal: 1,
            relativePath: path, sizeBytes: 1, quality: "720p", assetLocation: location)
    }
}
