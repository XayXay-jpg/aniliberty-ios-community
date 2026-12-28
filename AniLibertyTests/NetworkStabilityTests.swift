import XCTest
import Combine
@testable import AniLiberty

final class NetworkStabilityTests: XCTestCase {
    func testRetryBudgetAndPermanentErrors() {
        XCTAssertTrue(NetworkRetryPolicy.permits(AppError.network(statusCode: 503), retryNumber: 0))
        XCTAssertTrue(NetworkRetryPolicy.permits(URLError(.timedOut), retryNumber: 1))
        XCTAssertFalse(NetworkRetryPolicy.permits(AppError.network(statusCode: 503), retryNumber: 2))
        for code in [400, 401, 403, 404, 422] {
            XCTAssertFalse(NetworkRetryPolicy.permits(AppError.network(statusCode: code), retryNumber: 0))
        }
        XCTAssertFalse(NetworkRetryPolicy.permits(URLError(.badURL), retryNumber: 0))
    }
    func testRequestPreservesQueryAndEncodesValues() throws {
        let url = URL(string: "https://example.com/api?existing=1")!
        let request = try NetworkManager().createRequest(url: url, method: .GET,
            params: ["search": "a+b & привет", "ids": [1, 2]], body: nil, headers: nil)
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertTrue(items.contains(URLQueryItem(name: "existing", value: "1")))
        XCTAssertTrue(items.contains(URLQueryItem(name: "search", value: "a+b & привет")))
        XCTAssertTrue(request.url!.absoluteString.contains("%2B"))
        XCTAssertEqual(items.filter { $0.name == "ids[]" }.map(\.value), ["1", "2"])
    }
    func testInvalidBaseURLsThrowRatherThanCrash() {
        for value in ["relative/path", "file:///tmp/media", "https://"] {
            XCTAssertThrowsError(try NetworkManager().createRequest(url: URL(string: value)!, method: .GET,
                params: nil, body: nil, headers: nil))
        }
    }
    func testCompletedSubscriptionsAreReleasedIncludingSynchronousCompletion() {
        let requests = InFlightSubscriptions()
        for _ in 0..<100 { requests.subscribe(Just(1)) }
        XCTAssertEqual(requests.count, 0)
        let subject = PassthroughSubject<Int, Never>()
        requests.subscribe(subject)
        XCTAssertEqual(requests.count, 1)
        subject.send(completion: .finished)
        XCTAssertEqual(requests.count, 0)
    }
    func testCancellingSubscriptionsStopsDelivery() {
        let requests = InFlightSubscriptions()
        let subject = PassthroughSubject<Int, Never>()
        var values = [Int]()
        requests.subscribe(subject, receiveValue: { values.append($0) })
        requests.cancelAll()
        subject.send(1)
        XCTAssertEqual(requests.count, 0)
        XCTAssertTrue(values.isEmpty)
    }
}
