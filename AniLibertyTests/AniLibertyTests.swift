//
//  AniLibertyTests.swift
//  AniLibertyTests
//
//  Created by Antigravity on 06.10.2026.
//

import XCTest
@testable import AniLiberty

final class AniLibertyTests: XCTestCase {

    func testHLSDownloadStateProgress() {
        let notDownloaded = HLSDownloadState.notDownloaded
        XCTAssertEqual(notDownloaded.progress, 0.0)
        XCTAssertFalse(notDownloaded.isDownloaded)
        XCTAssertFalse(notDownloaded.isDownloading)

        let queued = HLSDownloadState.queued
        XCTAssertEqual(queued.progress, 0.0)
        XCTAssertFalse(queued.isDownloaded)
        XCTAssertTrue(queued.isDownloading)

        let downloading = HLSDownloadState.downloading(progress: 0.42)
        XCTAssertEqual(downloading.progress, 0.42)
        XCTAssertFalse(downloading.isDownloaded)
        XCTAssertTrue(downloading.isDownloading)

        let completed = HLSDownloadState.completed
        XCTAssertEqual(completed.progress, 1.0)
        XCTAssertTrue(completed.isDownloaded)
        XCTAssertFalse(completed.isDownloading)

        let failed = HLSDownloadState.failed(message: "Network error")
        XCTAssertEqual(failed.progress, 0.0)
        XCTAssertFalse(failed.isDownloaded)
        XCTAssertFalse(failed.isDownloading)
    }

    func testOfflineEpisodeItemEncodingDecoding() throws {
        let item = OfflineEpisodeItem(
            episodeID: "series_100_ep_1",
            seriesID: 100,
            seriesTitle: "Test Anime Title",
            episodeTitle: "Episode 1",
            ordinal: 1.0,
            relativePath: "episodes/100/1",
            sizeBytes: 104857600,
            quality: "1080p",
            downloadedAt: Date(timeIntervalSince1970: 1700000000),
            previewURL: URL(string: "https://example.com/preview.jpg"),
            posterURL: URL(string: "https://example.com/poster.jpg"),
            totalEpisodesCount: 12,
            state: .completed
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(item)

        let decoder = JSONDecoder()
        let decoded = try decoder.decode(OfflineEpisodeItem.self, from: data)

        XCTAssertEqual(decoded.episodeID, item.episodeID)
        XCTAssertEqual(decoded.seriesID, item.seriesID)
        XCTAssertEqual(decoded.seriesTitle, item.seriesTitle)
        XCTAssertEqual(decoded.episodeTitle, item.episodeTitle)
        XCTAssertEqual(decoded.ordinal, item.ordinal)
        XCTAssertEqual(decoded.relativePath, item.relativePath)
        XCTAssertEqual(decoded.sizeBytes, item.sizeBytes)
        XCTAssertEqual(decoded.quality, item.quality)
        XCTAssertEqual(decoded.totalEpisodesCount, item.totalEpisodesCount)
    }

    func testMenuItemsAllCases() {
        let allItems = MenuItemType.allCases
        XCTAssertFalse(allItems.isEmpty)
        XCTAssertTrue(allItems.contains(.feed))
        XCTAssertTrue(allItems.contains(.catalog))
        XCTAssertTrue(allItems.contains(.downloads))
    }
}
