import AVFoundation
import Combine
import XCTest
@testable import AniLiberty

/// Opt in with an AniLiberty release ID. Downloads one complete episode.
final class CDNLiveTests: XCTestCase {
    @MainActor func testCDN() async throws {
        guard let value = ProcessInfo.processInfo.environment["ANILIBERTY_LIVE_RELEASE_ID"],
              let id = Int(value), id > 0 else {
            throw XCTSkip("Set ANILIBERTY_LIVE_RELEASE_ID to test the external CDN")
        }
        let url = try XCTUnwrap(URL(string: "https://api.anilibria.app/api/v1/anime/releases/\(id)"))
        let (data, _) = try await URLSession.shared.data(from: url)
        let release = try JSONDecoder().decode(Series.self, from: data)
        let annotated = release.playlist.last { $0.openingRange != nil && $0.endingRange != nil && $0.video[.sd] != nil }
        let episode = try XCTUnwrap(annotated ?? release.playlist.last)
        let video = try XCTUnwrap(episode.video[.sd])
        // Use an isolated key, even if the user's library already contains this episode.
        let item = PlaylistItem(id: UUID().uuidString, ordinal: episode.ordinal, video: [.sd: video],
                                openingRange: episode.openingRange, endingRange: episode.endingRange, duration: episode.duration)
        let series = Series(id: -id, title: release.name?.main ?? "Test", playlist: [item])
        let service = HLSDownloadServiceImp.shared
        defer { service.delete(seriesID: series.id, episodeID: item.id) }
        let done = expectation(description: "series")
        var bag = Set<AnyCancellable>()
        service.observeState(for: item.id, seriesID: series.id).sink { state in
            switch state {
            case .queued: print("CDN retry queued")
            case .failed(let message): XCTFail(message); done.fulfill()
            case .completed: done.fulfill()
            default: break
            }
        }.store(in: &bag)
        service.download(episode: item, series: series, preferredQuality: .sd)
            .sink(onError: { XCTFail($0.message); done.fulfill() }).store(in: &bag)
        await fulfillment(of: [done], timeout: 650)
        bag.removeAll()
        let storage = HLSDownloadStorage()
        let path = try XCTUnwrap(storage.localAssetURL(seriesID: series.id, episodeID: item.id))
        let record = try XCTUnwrap(storage.getItem(for: series.id, episodeID: item.id))
        let local = record.playlistItem(localURL: path)
        XCTAssertEqual(local.openingRange, episode.openingRange)
        XCTAssertEqual(local.endingRange, episode.endingRange)
        XCTAssertEqual(local.duration, episode.duration)
        let asset = AVURLAsset(url: path)
        let duration = try await asset.load(.duration).seconds
        XCTAssertGreaterThan(duration, max(0, episode.duration - 5))
        XCTAssertTrue(asset.assetCache?.isPlayableOffline == true)
        let playerItem = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        playerItem.add(output)
        let player = AVPlayer(playerItem: playerItem)
        player.isMuted = true
        let skip = SkipViewModel()
        skip.set(mode: .manual)
        skip.set(item: PlayItem(index: 0, value: local, startTime: 0, quality: .sd, itemsCount: 1, localURL: path))
        var positions = [0.01 * duration, 0.5 * duration, 0.99 * duration]
        for range in [local.openingRange, local.endingRange].compactMap({ $0 }) {
            var target: Double?
            skip.skipHandler = { target = $0 }
            skip.update(time: Double(range.lowerBound))
            skip.skip()
            let seconds = try XCTUnwrap(target)
            XCTAssertEqual(seconds, Double(range.upperBound))
            if seconds < duration { positions.append(seconds) }
        }
        print("Offline episode \(episode.ordinal ?? 0), seek checks \(positions)")
        for position in positions {
            let time = CMTime(seconds: position, preferredTimescale: 600)
            let finished = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
            XCTAssertTrue(finished)
            player.play()
            var decoded = false
            for _ in 0..<100 {
                try await Task.sleep(nanoseconds: 100_000_000)
                if output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil) != nil {
                    decoded = true
                    break
                }
            }
            player.pause()
            XCTAssertTrue(decoded, "No frame near \(position) seconds")
        }
        player.replaceCurrentItem(with: nil)
    }
}
