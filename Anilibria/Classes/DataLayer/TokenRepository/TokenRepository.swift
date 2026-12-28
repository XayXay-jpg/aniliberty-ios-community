//
//  TokenRepository.swift
//  Anilibria
//
//  Created by Ivan Morozov on 27.10.2024.
//  Copyright © 2024 Иван Морозов. All rights reserved.
//

import DITranquillity
import Foundation
import Combine

final class TokenRepositoryPart: DIPart {
    static func load(container: DIContainer) {
        container.register(TokenRepositoryImp.init)
            .as(TokenRepository.self)
            .as(Clearable.self)
            .lifetime(.single)
    }
}

protocol TokenRepository: Clearable {
    func set(token: String) throws
    func getToken() -> AnyPublisher<String?, Never>
}

final class TokenRepositoryImp: TokenRepository {
    private let key: String = "USER_TOKEN"
    private let storage: SecureStorage

    init(storage: SecureStorage) {
        self.storage = storage
    }

    private let lock = NSLock()
    private var revision = UUID()
    private var buffered: String?

    func set(token: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try storage.save(key: key, item: token)
        revision = UUID()
        buffered = token
    }

    func getToken() -> AnyPublisher<String?, Never> {
        lock.lock()
        let token = buffered
        let requestedRevision = revision
        lock.unlock()
        if let token { return .just(token) }
        return storage.get(key: key).map { [weak self] token -> String? in
            guard let self else { return nil }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard self.revision == requestedRevision else { return self.buffered }
            self.buffered = token
            return token
        }.eraseToAnyPublisher()
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        buffered = nil
        revision = UUID()
        do { try storage.remove(key: key) }
        catch { PlaybackDiagnostics.record("token removal failed code=\((error as NSError).code)") }
    }
}
