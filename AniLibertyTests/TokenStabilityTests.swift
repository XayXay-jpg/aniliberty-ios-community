import XCTest
import Combine
@testable import AniLiberty

final class TokenStabilityTests: XCTestCase {
    func testStorageFailureThrowsAndDoesNotCacheAnUnsavedToken() {
        let storage = TestSecureStorage()
        storage.shouldFail = true
        let repository = TokenRepositoryImp(storage: storage)
        XCTAssertThrowsError(try repository.set(token: "unsaved"))
        var token: String? = "unexpected"
        let subscription = repository.getToken().sink { token = $0 }
        storage.tokens.send(nil)
        XCTAssertNil(token)
        withExtendedLifetime(subscription) {}
    }
    func testReadStartedBeforeLogoutCannotRestoreOldToken() {
        let storage = TestSecureStorage()
        let repository = TokenRepositoryImp(storage: storage)
        var token: String? = "unexpected"
        let subscription = repository.getToken().sink { token = $0 }
        repository.clear()
        storage.tokens.send("old-token")
        XCTAssertNil(token)
        withExtendedLifetime(subscription) {}
    }
}

private final class TestSecureStorage: SecureStorage {
    var shouldFail = false
    let tokens = PassthroughSubject<String?, Never>()
    func save<T: Codable>(key: String, item: T) throws {
        if shouldFail { throw CocoaError(.fileWriteNoPermission) }
    }
    func get<T: Codable>(key: String) -> AnyPublisher<T?, Never> {
        tokens.map { $0 as? T }.eraseToAnyPublisher()
    }
    func remove(key: String) throws {}
}
