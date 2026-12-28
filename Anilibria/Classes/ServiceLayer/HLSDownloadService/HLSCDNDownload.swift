import Foundation

/// Only the plain MPEG-TS VOD format served by AniLiberty can be staged.
/// Leave master playlists, byte ranges, separate tracks and encryption to AVFoundation.
struct HLSMediaPlaylist {
    let segments: [URL]
    let durations: [Double]
    let localPlaylist: Data

    init(data: Data, source: URL) throws {
        guard let text = String(data: data, encoding: .utf8), text.hasPrefix("#EXTM3U") else {
            throw URLError(.cannotParseResponse)
        }
        let tags = ["#EXTM3U", "#EXT-X-VERSION", "#EXT-X-TARGETDURATION", "#EXT-X-MEDIA-SEQUENCE",
                    "#EXT-X-PLAYLIST-TYPE", "#EXT-X-INDEPENDENT-SEGMENTS", "#EXT-X-DISCONTINUITY",
                    "#EXTINF", "#EXT-X-ENDLIST"]
        var urls: [URL] = []
        var lengths: [Double] = []
        var lines: [String] = []
        var expectsSegment = false
        for line in text.components(separatedBy: .newlines) where !line.isEmpty {
            if line.hasPrefix("#") {
                let tag = String(line.prefix { $0 != ":" })
                guard tags.contains(tag) else { throw URLError(.unsupportedURL) }
                if tag == "#EXTINF" {
                    guard !expectsSegment, line.hasPrefix("#EXTINF:"),
                          let seconds = Double(line.dropFirst(8).prefix { $0 != "," }),
                          seconds.isFinite, seconds > 0 else { throw URLError(.cannotParseResponse) }
                    lengths.append(seconds)
                    expectsSegment = true
                }
                lines.append(line)
            } else {
                guard expectsSegment, let url = URL(string: line, relativeTo: source)?.absoluteURL,
                      url.host == source.host, HLSCDNDownload.allows(url), url.pathExtension == "ts"
                else { throw URLError(.unsupportedURL) }
                lines.append("\(urls.count).ts")
                urls.append(url)
                expectsSegment = false
            }
        }
        guard !urls.isEmpty, !expectsSegment, lines.last == "#EXT-X-ENDLIST" else {
            throw URLError(.cannotParseResponse)
        }
        segments = urls
        durations = lengths
        localPlaylist = Data((lines.joined(separator: "\n") + "\n").utf8)
    }
}

final class HLSCDNDownload: NSObject, URLSessionTaskDelegate {
    static func allows(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return host.hasSuffix(".libria.fun")
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(Self.allows) == true ? request : nil)
    }

    static func isTransient(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost,
                NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorSecureConnectionFailed].contains(ns.code)
    }

    func stage(_ source: URL, in directory: URL, progress: @escaping (Double) -> Void) async throws {
        guard Self.allows(source) else { throw URLError(.unsupportedURL) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 35
        config.httpMaximumConnectionsPerHost = 4
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let manifest = try await fetch(source, session: session)
        let playlist = try HLSMediaPlaylist(data: manifest, source: source)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let urls = playlist.segments
        try await withThrowingTaskGroup(of: Void.self) { group in
            var completed = 0
            for (index, url) in urls.enumerated() {
                if index >= 6 {
                    try await group.next()
                    completed += 1
                    progress(Double(completed) / Double(urls.count))
                }
                group.addTask {
                    let bytes = try await self.fetch(url, session: session)
                    try Task.checkCancellation()
                    try bytes.write(to: directory.appendingPathComponent("\(index).ts"))
                }
            }
            while try await group.next() != nil {
                completed += 1
                progress(Double(completed) / Double(urls.count))
            }
        }
        try Task.checkCancellation()
        try playlist.localPlaylist.write(to: directory.appendingPathComponent("index.m3u8"))
    }

    private func fetch(_ url: URL, session: URLSession) async throws -> Data {
        let retryLimit = 8
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(from: url)
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if [408, 500, 502, 503, 504].contains(http.statusCode) { throw URLError(.networkConnectionLost) }
                guard http.statusCode == 200, !data.isEmpty else { throw URLError(.badServerResponse) }
                if url.pathExtension == "ts", data.first != 0x47 || data.count % 188 != 0 {
                    throw URLError(.cannotDecodeContentData)
                }
                return data
            } catch {
                guard attempt < retryLimit, Self.isTransient(error) else { throw error }
                try await Task.sleep(nanoseconds: UInt64(min(4, 1 << attempt)) * 250_000_000)
                attempt += 1
            }
        }
    }
}
