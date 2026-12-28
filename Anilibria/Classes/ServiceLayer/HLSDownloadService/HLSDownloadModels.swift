//
//  HLSDownloadModels.swift
//  Anilibria
//
//  Created by Antigravity on 27.09.2026.
//

import Foundation

public enum HLSDownloadState: Equatable, Hashable {
    case notDownloaded
    case queued
    case downloading(progress: Double)
    case completed
    case failed(message: String)

    public var isDownloaded: Bool {
        if case .completed = self { return true }
        return false
    }

    public var isDownloading: Bool {
        switch self {
        case .queued, .downloading:
            return true
        default:
            return false
        }
    }

    public var progress: Double {
        if case .downloading(let value) = self {
            return value.isFinite ? min(max(value, 0), 1) : 0
        } else if case .completed = self {
            return 1.0
        }
        return 0.0
    }
}

public enum OfflineAssetLocation: String, Codable {
    case legacyApplicationSupport
    case systemHome
}

// A missing value identifies pre-migration records. Both intervals can legitimately be absent.
struct EpisodeTiming: Codable, Hashable {
    let opening: Range<Int>?
    let ending: Range<Int>?
    let duration: TimeInterval

    init(_ episode: PlaylistItem) {
        opening = episode.openingRange
        ending = episode.endingRange
        duration = episode.duration
    }
}

public struct OfflineEpisodeItem: Codable, Hashable {
    public let episodeID: String
    public let seriesID: Int
    public let seriesTitle: String
    public let episodeTitle: String
    public let ordinal: Double?
    public let relativePath: String
    public let assetLocation: OfflineAssetLocation
    public let sizeBytes: Int64
    public let quality: String
    public let downloadedAt: Date
    public let previewURL: URL?
    public let posterURL: URL?
    public let totalEpisodesCount: Int?
    var timing: EpisodeTiming?
    public var state: HLSDownloadState = .completed

    enum CodingKeys: String, CodingKey {
        case timing
        case episodeID
        case seriesID
        case seriesTitle
        case episodeTitle
        case ordinal
        case relativePath
        case assetLocation
        case isUnavailable
        case sizeBytes
        case quality
        case downloadedAt
        case previewURL
        case posterURL
        case totalEpisodesCount
    }

    public init(
        episodeID: String,
        seriesID: Int,
        seriesTitle: String,
        episodeTitle: String,
        ordinal: Double?,
        relativePath: String,
        sizeBytes: Int64,
        quality: String,
        downloadedAt: Date = Date(),
        previewURL: URL? = nil,
        posterURL: URL? = nil,
        totalEpisodesCount: Int? = nil,
        state: HLSDownloadState = .completed,
        assetLocation: OfflineAssetLocation = .legacyApplicationSupport
    ) {
        self.episodeID = episodeID
        self.seriesID = seriesID
        self.seriesTitle = seriesTitle
        self.episodeTitle = episodeTitle
        self.ordinal = ordinal
        self.relativePath = relativePath
        self.assetLocation = assetLocation
        self.sizeBytes = sizeBytes
        self.quality = quality
        self.downloadedAt = downloadedAt
        self.previewURL = previewURL
        self.posterURL = posterURL
        self.totalEpisodesCount = totalEpisodesCount
        self.state = state
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        timing = try? container.decode(EpisodeTiming.self, forKey: .timing)
        self.episodeID = try container.decode(String.self, forKey: .episodeID)
        self.seriesID = try container.decode(Int.self, forKey: .seriesID)
        self.seriesTitle = try container.decode(String.self, forKey: .seriesTitle)
        self.episodeTitle = try container.decode(String.self, forKey: .episodeTitle)
        self.ordinal = try container.decodeIfPresent(Double.self, forKey: .ordinal)
        self.relativePath = try container.decode(String.self, forKey: .relativePath)
        self.assetLocation = try container.decodeIfPresent(OfflineAssetLocation.self, forKey: .assetLocation) ?? .legacyApplicationSupport
        self.sizeBytes = try container.decode(Int64.self, forKey: .sizeBytes)
        self.quality = try container.decode(String.self, forKey: .quality)
        self.downloadedAt = try container.decode(Date.self, forKey: .downloadedAt)
        self.previewURL = try container.decodeIfPresent(URL.self, forKey: .previewURL)
        self.posterURL = try container.decodeIfPresent(URL.self, forKey: .posterURL)
        self.totalEpisodesCount = try container.decodeIfPresent(Int.self, forKey: .totalEpisodesCount)
        let unavailable = try container.decodeIfPresent(Bool.self, forKey: .isUnavailable) ?? false
        self.state = unavailable ? .failed(message: "Скачанная серия недоступна. Скачайте её повторно.") : .completed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(timing, forKey: .timing)
        try container.encode(episodeID, forKey: .episodeID)
        try container.encode(seriesID, forKey: .seriesID)
        try container.encode(seriesTitle, forKey: .seriesTitle)
        try container.encode(episodeTitle, forKey: .episodeTitle)
        try container.encodeIfPresent(ordinal, forKey: .ordinal)
        try container.encode(relativePath, forKey: .relativePath)
        try container.encode(assetLocation, forKey: .assetLocation)
        if case .failed = state { try container.encode(true, forKey: .isUnavailable) }
        try container.encode(sizeBytes, forKey: .sizeBytes)
        try container.encode(quality, forKey: .quality)
        try container.encode(downloadedAt, forKey: .downloadedAt)
        try container.encodeIfPresent(previewURL, forKey: .previewURL)
        try container.encodeIfPresent(posterURL, forKey: .posterURL)
        try container.encodeIfPresent(totalEpisodesCount, forKey: .totalEpisodesCount)
    }

    public var isDownloaded: Bool {
        state.isDownloaded
    }

    public var isDownloading: Bool {
        state.isDownloading
    }

    public var progress: Double {
        state.progress
    }

    func playlistItem(localURL: URL) -> PlaylistItem {
        PlaylistItem(id: episodeID, title: episodeTitle, preview: previewURL, ordinal: ordinal,
                     video: [.fullHd: localURL], openingRange: timing?.opening,
                     endingRange: timing?.ending, duration: timing?.duration ?? 0)
    }

    public var storageKey: String {
        "\(seriesID)_\(episodeID)"
    }
}

public struct DownloadedSeriesGroup: Hashable {
    public let seriesID: Int
    public let seriesTitle: String
    public let posterURL: URL?
    public let totalEpisodesCount: Int?
    public var episodes: [OfflineEpisodeItem]

    public init(
        seriesID: Int,
        seriesTitle: String,
        posterURL: URL?,
        totalEpisodesCount: Int?,
        episodes: [OfflineEpisodeItem]
    ) {
        self.seriesID = seriesID
        self.seriesTitle = seriesTitle
        self.posterURL = posterURL
        self.totalEpisodesCount = totalEpisodesCount
        self.episodes = episodes
    }

    public var totalSize: Int64 {
        episodes.filter { $0.isDownloaded }.reduce(0) { $0 + $1.sizeBytes }
    }

    public var downloadedCount: Int {
        episodes.filter { $0.isDownloaded }.count
    }

    public var downloadingCount: Int {
        episodes.filter { $0.isDownloading }.count
    }

    public var isDownloading: Bool {
        downloadingCount > 0
    }

    public var overallProgress: Double {
        let downloadingEpisodes = episodes.filter { $0.isDownloading }
        guard !downloadingEpisodes.isEmpty else { return 0 }
        let total = downloadingEpisodes.reduce(0.0) { $0 + $1.progress }
        return total / Double(downloadingEpisodes.count)
    }

    public var isAllDownloaded: Bool {
        if let total = totalEpisodesCount, total > 0 {
            return downloadedCount >= total
        }
        return false
    }
}
