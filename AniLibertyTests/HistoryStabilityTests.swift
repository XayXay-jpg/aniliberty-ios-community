import XCTest
import CoreData
@testable import AniLiberty

final class HistoryStabilityTests: XCTestCase {
    func testUnreadablePersistentStoreFallsBackWithoutDeletingOriginal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.sqlite")
        let original = Data("invalid sqlite database".utf8)
        try original.write(to: url)
        let holder = CoreDataHolder(storeURL: url, inMemory: false)
        XCTAssertNotNil(holder.storageError)
        XCTAssertFalse(holder.isPersistentStoreAvailable)
        XCTAssertEqual(holder.context.persistentStoreCoordinator?.persistentStores.first?.type, NSInMemoryStoreType)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }
    func testFallbackCannotDiscardPendingHistoryMigration() throws {
        let key = "HISTORY_KEY_2"
        let original = UserDefaults.standard.object(forKey: key)
        defer {
            if let original { UserDefaults.standard.set(original, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let migration = Data("{\"items\":[]}".utf8)
        UserDefaults.standard.set(migration, forKey: key)
        _ = HistoryRepositoryImp(holder: CoreDataHolder(storeURL: nil, inMemory: true))
        XCTAssertEqual(UserDefaults.standard.data(forKey: key), migration)
    }
}
