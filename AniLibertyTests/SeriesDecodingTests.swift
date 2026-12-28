import XCTest
@testable import AniLiberty

final class SeriesDecodingTests: XCTestCase {
    @MainActor func testBackgroundDecodePreservesDescriptionForDisplay() async throws {
        let data = Data(#"{"id":42,"description":"<b>Описание</b>"}"#.utf8)
        let series = try await Task.detached {
            try JSONDecoder().decode(Series.self, from: data)
        }.value
        XCTAssertEqual(series.desc?.string.trimmingCharacters(in: .whitespacesAndNewlines), "Описание")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(series)) as? [String: Any]
        XCTAssertEqual(json?["description"] as? String, "<b>Описание</b>")
    }
}
