//
//  CoreDataHolderPart.swift
//  Anilibria
//
//  Created by Ivan Morozov on 13.11.2025.
//  Copyright © 2025 Иван Морозов. All rights reserved.
//

import Foundation
import DITranquillity
import CoreData
import Combine

final class CoreDataHolderPart: DIPart {
    static func load(container: DIContainer) {
        container.register { CoreDataHolder() }
            .lifetime(.single)
    }
}

final class CoreDataHolder {
    private var container: NSPersistentContainer
    @Published private(set) var storageError: String?
    private(set) var isPersistentStoreAvailable = false

    var context: NSManagedObjectContext { container.viewContext }

    convenience init() { self.init(storeURL: nil, inMemory: false) }

    init(storeURL: URL?, inMemory: Bool) {
        container = NSPersistentContainer(name: "DataStorage")
        if inMemory {
            let description = NSPersistentStoreDescription()
            description.type = NSInMemoryStoreType
            container.persistentStoreDescriptions = [description]
        } else if let storeURL {
            container.persistentStoreDescriptions = [NSPersistentStoreDescription(url: storeURL)]
        }
        container.persistentStoreDescriptions.forEach { $0.shouldAddStoreAsynchronously = false }
        var loadError: Error?
        container.loadPersistentStores { _, error in loadError = error }
        if let loadError {
            log(.error, "History store unavailable: \(loadError)")
            storageError = "Не удалось открыть историю просмотров. Приложение продолжит работу, но новая история пока сохраняется только до закрытия. Исходная база сохранена."
            let fallback = NSPersistentContainer(name: "DataStorage", managedObjectModel: container.managedObjectModel)
            let description = NSPersistentStoreDescription()
            description.type = NSInMemoryStoreType
            description.shouldAddStoreAsynchronously = false
            fallback.persistentStoreDescriptions = [description]
            fallback.loadPersistentStores { _, error in
                if let error { PlaybackDiagnostics.record("history fallback failed code=\((error as NSError).code)") }
            }
            container = fallback
        } else {
            isPersistentStoreAvailable = !inMemory
        }
        container.viewContext.automaticallyMergesChangesFromParent = true
        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
    }

    func getBackgroundContext() -> AnyPublisher<NSManagedObjectContext, Never> {
        AnyPublisher.create { [weak self] promise in
            guard let self else { promise(.completed); return AnyCancellable {} }
            self.container.performBackgroundTask { context in
                promise(.send(context))
                promise(.completed)
            }
            return AnyCancellable {}
        }
    }
}

extension CoreDataHolder: Loggable {
    var defaultLoggingTag: LogTag { .unnamed }
}
