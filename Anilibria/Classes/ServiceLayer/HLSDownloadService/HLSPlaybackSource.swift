import Foundation

/// One VOD timeline. Changing routes replaces the HTTP connection pool, never
/// the AVPlayer, its clock, or the requested segment index.
actor HLSPlaybackSource {
    private let configuration: URLSessionConfiguration
    private var session: URLSession
    private var playlist: HLSMediaPlaylist?
    private var closed = false

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 20
        configuration.httpMaximumConnectionsPerHost = 4
        self.configuration = configuration
        session = URLSession(configuration: configuration, delegate: HLSCDNDownload(), delegateQueue: nil)
    }

    func changeRoute() {
        guard !closed else { return }
        session.invalidateAndCancel()
        session = URLSession(configuration: configuration, delegate: HLSCDNDownload(), delegateQueue: nil)
    }

    func close() {
        closed = true
        session.invalidateAndCancel()
    }

    deinit { session.invalidateAndCancel() }

    func prepare(_ url: URL) async throws {
        guard HLSCDNDownload.allows(url) else { throw URLError(.unsupportedURL) }
        let data = try await fetch(url, duration: nil)
        playlist = try HLSMediaPlaylist(data: data, source: url)
    }

    func data(for name: String) async throws -> Data {
        guard let playlist, !closed else { throw CancellationError() }
        if name == "index.m3u8" { return playlist.localPlaylist }
        guard name.hasSuffix(".ts"), let index = Int(name.dropLast(3)),
              name == "\(index).ts", playlist.segments.indices.contains(index) else { throw URLError(.badURL) }
        return try await fetch(playlist.segments[index], duration: playlist.durations[index])
    }

    private func fetch(_ url: URL, duration: Double?) async throws -> Data {
        for attempt in 0...5 {
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            let active = session
            do {
                let (data, response) = try await active.data(from: url)
                try Task.checkCancellation()
                guard !closed else { throw CancellationError() }
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if [408, 500, 502, 503, 504].contains(http.statusCode) { throw URLError(.networkConnectionLost) }
                guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
                if let duration, !HLSSegment.covers(data, duration: duration) {
                    throw URLError(.cannotDecodeContentData)
                }
                return data
            } catch {
                try Task.checkCancellation()
                guard !closed else { throw CancellationError() }
                guard attempt < 5 else { throw error }
                if active !== session { continue }
                let code = (error as? URLError)?.code
                guard HLSCDNDownload.isTransient(error) || code == .notConnectedToInternet ||
                        code == .cannotDecodeContentData else { throw error }
                try await Task.sleep(nanoseconds: UInt64(min(4, 1 << attempt)) * 250_000_000)
            }
        }
        throw URLError(.cannotLoadFromNetwork)
    }
}
