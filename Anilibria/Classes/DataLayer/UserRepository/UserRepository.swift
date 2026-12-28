import DITranquillity
import Foundation

final class UserRepositoryPart: DIPart {
    static func load(container: DIContainer) {
        container.register(UserRepositoryImp.init)
            .as(UserRepository.self)
            .as(Clearable.self)
            .lifetime(.single)
    }
}

protocol UserRepository: Clearable {
    func set(user: User)
    func getUser() -> User?
}

final class UserRepositoryImp: UserRepository {
    private let key: String = "USER_KEY"

    private let lock = NSLock()
    private var buffered: User?

    func set(user: User) {
        lock.lock()
        defer { lock.unlock() }
        self.buffered = user
        UserDefaults.standard[key] = user
    }

    func getUser() -> User? {
        lock.lock()
        defer { lock.unlock() }
        if let user = self.buffered {
            return user
        }

        self.buffered = UserDefaults.standard[key]
        return self.buffered
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        self.buffered = nil
        UserDefaults.standard[key] = nil
    }
}
