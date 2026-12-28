import Combine
import Foundation

/// Retains only unfinished subscriptions, including publishers that complete synchronously.
final class InFlightSubscriptions {
    private let lock = NSLock()
    private var subscriptions: [UUID: AnyCancellable] = [:]
    private var starting = Set<UUID>()
    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return subscriptions.count + starting.count
    }

    func subscribe<P: Publisher>(_ publisher: P, receiveValue: @escaping (P.Output) -> Void = { _ in },
                                receiveCompletion: @escaping (Subscribers.Completion<P.Failure>) -> Void = { _ in }) {
        let id = UUID()
        lock.lock()
        starting.insert(id)
        lock.unlock()
        let subscription = publisher.sink(receiveCompletion: { [weak self] completion in
            self?.remove(id)
            receiveCompletion(completion)
        }, receiveValue: receiveValue)
        lock.lock()
        if starting.remove(id) != nil { subscriptions[id] = subscription }
        lock.unlock()
    }
    private func remove(_ id: UUID) {
        lock.lock()
        starting.remove(id)
        let subscription = subscriptions.removeValue(forKey: id)
        lock.unlock()
        subscription?.cancel()
    }
    func cancelAll() {
        lock.lock()
        let active = Array(subscriptions.values)
        subscriptions.removeAll()
        starting.removeAll()
        lock.unlock()
        active.forEach { $0.cancel() }
    }
    deinit { cancelAll() }
}
