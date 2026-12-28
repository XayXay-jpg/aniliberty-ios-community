import XCTest
import Combine
@testable import AniLiberty

final class PublisherStabilityTests: XCTestCase {
    func testExtraDemandDoesNotStartOperationAgain() {
        var starts = 0
        let publisher = AnyPublisher<Int, Never>.create { _ in starts += 1; return AnyCancellable {} }
        let subscriber = DemandSubscriber()
        publisher.subscribe(subscriber)
        subscriber.subscription?.request(.max(1))
        subscriber.subscription?.request(.max(2))
        XCTAssertEqual(starts, 1)
        subscriber.subscription?.cancel()
    }
    func testCancellationAndTerminalCompletionRejectLateEvents() {
        var promise: AnyPublisher<Int, Never>.Promise?
        var cancelled = false
        let publisher = AnyPublisher<Int, Never>.create { promise = $0; return AnyCancellable { cancelled = true } }
        var values = [Int]()
        let subscription = publisher.sink { values.append($0) }
        promise?(.send(1))
        subscription.cancel()
        promise?(.send(2))
        XCTAssertTrue(cancelled)
        XCTAssertEqual(values, [1])
    }
    func testSynchronousCompletionReleasesOperation() {
        var released = false
        let publisher = AnyPublisher<Int, Never>.create {
            $0(.completed)
            return AnyCancellable { released = true }
        }
        let subscription = publisher.sink { _ in XCTFail("unexpected value") }
        XCTAssertTrue(released)
        withExtendedLifetime(subscription) {}
    }
}

private final class DemandSubscriber: Subscriber {
    typealias Input = Int
    typealias Failure = Never
    var subscription: Subscription?
    func receive(subscription: Subscription) { self.subscription = subscription }
    func receive(_ input: Int) -> Subscribers.Demand { .none }
    func receive(completion: Subscribers.Completion<Never>) { subscription = nil }
}
