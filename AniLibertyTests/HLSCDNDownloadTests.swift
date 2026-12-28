import XCTest
@testable import AniLiberty

final class HLSCDNDownloadTests: XCTestCase {
    private func playlist(_ body: String) throws -> HLSMediaPlaylist {
        let source = try XCTUnwrap(URL(string: "https://cache.libria.fun/videos/123/episode.m3u8?source=test"))
        return try HLSMediaPlaylist(data: Data(("#EXTM3U\r\n" + body).utf8), source: source)
    }

    func testRewritesOnlySegmentPathsAndPreservesOrderAndTiming() throws {
        let media = try playlist("""
        #EXT-X-TARGETDURATION:10
        #EXTINF:9.75,
        a.ts?sig=one%2Btwo
        #EXT-X-DISCONTINUITY
        #EXTINF:8.1,
        https://cache.libria.fun/videos/123/b.ts
        #EXT-X-ENDLIST
        """)
        XCTAssertEqual(media.segments.map(\.absoluteString), [
            "https://cache.libria.fun/videos/123/a.ts?sig=one%2Btwo",
            "https://cache.libria.fun/videos/123/b.ts"
        ])
        XCTAssertEqual(String(decoding: media.localPlaylist, as: UTF8.self), """
        #EXTM3U
        #EXT-X-TARGETDURATION:10
        #EXTINF:9.75,
        0.ts
        #EXT-X-DISCONTINUITY
        #EXTINF:8.1,
        1.ts
        #EXT-X-ENDLIST

        """)
    }

    func testRejectsIncompleteEncryptedAndExternalPlaylists() {
        for body in ["#EXTINF:10,\na.ts", "#EXTINF:9,\n#EXT-X-ENDLIST", "#EXT-X-ENDLIST",
                     "#EXT-X-KEY:METHOD=AES-128,URI=\"key\"\n#EXTINF:2,\na.ts\n#EXT-X-ENDLIST",
                     "#EXT-X-BYTERANGE:188@0\n#EXTINF:1,\na.ts\n#EXT-X-ENDLIST",
                     "#EXTINF:4,\nhttps://example.org/a.ts\n#EXT-X-ENDLIST",
                     "#EXTINF:4,\nhttp://cache.libria.fun/a.ts\n#EXT-X-ENDLIST"] {
            XCTAssertThrowsError(try playlist(body))
        }
    }

    func testCDNRedirectPolicy() throws {
        XCTAssertTrue(HLSCDNDownload.allows(try XCTUnwrap(URL(string: "https://cache-cloud13.libria.fun/a.ts"))))
        for value in ["https://libria.fun.example.org/a.ts", "http://cache.libria.fun/a.ts",
                      "https://user@cache.libria.fun/a.ts", "https://127.0.0.1/a.ts", "file:///a.ts"] {
            XCTAssertFalse(HLSCDNDownload.allows(try XCTUnwrap(URL(string: value))))
        }
    }

    func testTimeoutAndHandshakeFailuresRetryButCertificateErrorsDoNot() {
        for code in [URLError.timedOut, .networkConnectionLost, .secureConnectionFailed] {
            XCTAssertTrue(HLSCDNDownload.isTransient(URLError(code)))
        }
        for code in [URLError.cancelled, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                     .serverCertificateHasUnknownRoot, .unsupportedURL, .badServerResponse] {
            XCTAssertFalse(HLSCDNDownload.isTransient(URLError(code)))
        }
    }

    func testLoopbackImportServesStagedBytes() async throws {
        let server = try HLSStagingServer()
        let media = try playlist("#EXTINF:1,\na.ts\n#EXT-X-ENDLIST")
        try FileManager.default.createDirectory(at: server.directory, withIntermediateDirectories: true)
        try media.localPlaylist.write(to: server.directory.appendingPathComponent("index.m3u8"))
        let bytes = Data(repeating: 0x47, count: 188)
        try bytes.write(to: server.directory.appendingPathComponent("0.ts"))
        let url = try await server.start()
        XCTAssertEqual(url.host, "127.0.0.1")
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel(); withExtendedLifetime(server) {} }
        let (manifest, _) = try await session.data(from: url)
        let (segment, _) = try await session.data(from: url.deletingLastPathComponent().appendingPathComponent("0.ts"))
        XCTAssertEqual(manifest, media.localPlaylist)
        XCTAssertEqual(segment, bytes)
    }
}
