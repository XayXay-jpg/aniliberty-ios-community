import XCTest
@testable import AniLiberty

final class HLSSegmentTests: XCTestCase {
    func testCleanEOFAfterWholePacketsDoesNotImplyCompleteVideo() {
        let start = packet(0)
        let short = start + packet(30_000)
        let complete = short + packet(176_250)
        XCTAssertFalse(HLSSegment.covers(short, duration: 2))
        XCTAssertTrue(HLSSegment.covers(complete, duration: 2))
        XCTAssertFalse(HLSSegment.covers(complete.dropLast(), duration: 2))
        XCTAssertFalse(HLSSegment.covers(complete, duration: .nan))
        var corrupt = complete
        corrupt[188] = 0
        XCTAssertFalse(HLSSegment.covers(corrupt, duration: 2))
    }

    func testTimestampWrapReorderedFramesAndAdaptationField() {
        let wrap: Int64 = 1 << 33
        let segment = packet(wrap - 90_000) + packet(86_250, adaptation: 7) + packet(20_000)
        XCTAssertTrue(HLSSegment.covers(segment, duration: 2))
        XCTAssertFalse(HLSSegment.covers(segment, duration: 4))
        XCTAssertFalse(HLSSegment.covers(packet(0) + packet(176_250, stream: 0xc0), duration: 2))
    }

    func testInvalidDurationIsRejectedBeforeLoadingSegments() throws {
        let url = try XCTUnwrap(URL(string: "https://cache.libria.fun/test.m3u8"))
        for value in ["nan", "inf", "-1", "0", ""] {
            let bytes = Data("#EXTM3U\n#EXTINF:\(value),\n1.ts\n#EXT-X-ENDLIST\n".utf8)
            XCTAssertThrowsError(try HLSMediaPlaylist(data: bytes, source: url))
        }
    }

    func testCleanlyTruncatedSegmentRetriesSameURLBeforeDelivery() async throws {
        let short = packet(0) + packet(30_000)
        let complete = short + packet(176_250)
        let manifest = Data("#EXTM3U\n#EXTINF:2,\npart.ts?key=one%2Btwo\n#EXT-X-ENDLIST\n".utf8)
        let url = try XCTUnwrap(URL(string: "https://cache.libria.fun/test.m3u8"))
        let segment = try XCTUnwrap(URL(string: "part.ts?key=one%2Btwo", relativeTo: url)?.absoluteURL)
        SegmentProtocol.stub([(url, manifest), (segment, short), (segment, complete)])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SegmentProtocol.self]
        let source = HLSPlaybackSource(configuration: config)
        try await source.prepare(url)
        let result = try await source.data(for: "0.ts")
        XCTAssertEqual(result, complete)
        await source.close()
    }

    private func packet(_ pts: Int64, adaptation: Int = 0, stream: UInt8 = 0xe0) -> Data {
        var bytes: [UInt8] = [0x47, 0x41, 0x00, adaptation == 0 ? 0x10 : 0x30]
        if adaptation > 0 {
            bytes.append(UInt8(adaptation))
            bytes += Array(repeating: 0, count: adaptation)
        }
        bytes += [0, 0, 1, stream, 0, 0, 0x80, 0x80, 5]
        bytes.append(0x21 | UInt8((pts >> 29) & 14))
        bytes.append(UInt8(truncatingIfNeeded: pts >> 22))
        bytes.append(1 | UInt8((pts >> 14) & 254))
        bytes.append(UInt8(truncatingIfNeeded: pts >> 7))
        bytes.append(1 | UInt8((pts << 1) & 254))
        return Data(bytes + Array(repeating: 0xff, count: 188 - bytes.count))
    }
}

private final class SegmentProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var responses = [(URL, Data)]()

    static func stub(_ values: [(URL, Data)]) {
        lock.lock()
        defer { lock.unlock() }
        responses = values
    }

    private static func next(_ url: URL) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard responses.first?.0 == url else { return nil }
        return responses.removeFirst().1
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let bytes = Self.next(url),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Length": String(bytes.count)]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
