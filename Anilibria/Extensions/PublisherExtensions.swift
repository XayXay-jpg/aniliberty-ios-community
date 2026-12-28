import Combine
import Foundation

public extension Publisher {
    func afterDone(_ action: @escaping ActionFunc) -> Publishers.HandleEvents<Self> {
        return self.handleEvents(receiveCompletion: { _ in action()})
    }

    func manageActivity(_ activity: ActivityDisposable?) -> Publishers.HandleEvents<Self> {
        return self.afterDone {
            activity?.dispose()
        }
    }

    func `do`(onNext: ((Output) -> Void)?) -> Publishers.HandleEvents<Self> {
        return self.handleEvents(receiveOutput: { value in onNext?(value) })
    }

    func sink(onNext: ((Output) -> Void)? = nil, onError: ((Error) -> Void)? = nil) -> AnyCancellable {
        self.sink { completion in
            switch completion {
            case .finished: break
            case .failure(let error):
                onError?(error)
            }
        } receiveValue: { value in
            onNext?(value)
        }
    }
}

public extension AnyPublisher {
    @frozen enum PromiseResult {
        case send(Output)
        case failure(Failure)
        case completed
    }

    typealias Promise = (PromiseResult) -> Void

    static func create(_ attemptToFulfill: @escaping (@escaping Promise) -> AnyCancellable) -> AnyPublisher<Output, Failure> {
        return PromisePublisher(attemptToFulfill).eraseToAnyPublisher()
    }
}

extension AnyPublisher {
    struct PromisePublisher: Publisher {
        let attemptToFulfill: (@escaping Promise) -> AnyCancellable

        init(_ attemptToFulfill: @escaping (@escaping Promise) -> AnyCancellable) {
            self.attemptToFulfill = attemptToFulfill
        }

        func receive<S>(subscriber: S) where S: Subscriber, Failure == S.Failure, Output == S.Input {
            let subscription = PromiseSubscription(attemptToFulfill, subscriber: subscriber)
            subscriber.receive(subscription: subscription)
        }
    }
}

extension AnyPublisher {
    class PromiseSubscription<S: Subscriber>: Subscription where S.Input == Output, S.Failure == Failure {
        private let lock = NSRecursiveLock()
        private let attemptToFulfill: (@escaping Promise) -> AnyCancellable
        private var subscriber: S?
        private var cancellable: AnyCancellable?
        private var started = false
        private var demand: Subscribers.Demand = .none

        init(_ attemptToFulfill: @escaping (@escaping Promise) -> AnyCancellable, subscriber: S) {
            self.attemptToFulfill = attemptToFulfill
            self.subscriber = subscriber
        }

        func request(_ additionalDemand: Subscribers.Demand) {
            guard additionalDemand > .none else { return }
            lock.lock()
            guard subscriber != nil else { lock.unlock(); return }
            demand += additionalDemand
            let shouldStart = !started
            started = true
            lock.unlock()
            guard shouldStart else { return }
            let operation = attemptToFulfill { [weak self] result in self?.deliver(result) }
            lock.lock()
            let terminated = subscriber == nil
            if !terminated { cancellable = operation }
            lock.unlock()
            if terminated { operation.cancel() }
        }

        private func deliver(_ result: PromiseResult) {
            lock.lock()
            guard let subscriber else { lock.unlock(); return }
            switch result {
            case .send(let value):
                guard demand > .none else { lock.unlock(); return }
                demand -= 1
                let more = subscriber.receive(value)
                demand += more
                lock.unlock()
            case .failure(let error):
                self.subscriber = nil
                let operation = cancellable
                cancellable = nil
                subscriber.receive(completion: .failure(error))
                lock.unlock()
                operation?.cancel()
            case .completed:
                self.subscriber = nil
                let operation = cancellable
                cancellable = nil
                subscriber.receive(completion: .finished)
                lock.unlock()
                operation?.cancel()
            }
        }

        func cancel() {
            lock.lock()
            subscriber = nil
            let operation = cancellable
            cancellable = nil
            lock.unlock()
            operation?.cancel()
        }
    }
}

public extension AnyPublisher where Failure == Error {
    static func create<T: AsyncSequence>(
        _ sequence: T,
        priority: TaskPriority? = nil
    ) -> AnyPublisher<Output, Failure> where T.Element == Output {
        create { promise in
            let task = Task(priority: priority) {
                do {
                    for try await result in sequence {
                        promise(.send(result))
                    }
                    promise(.completed)
                } catch {
                    promise(.failure(error))
                }
            }

            return AnyCancellable { task.cancel() }
        }
        .receive(on: RunLoop.current)
        .eraseToAnyPublisher()
    }

    static func create(
        priority: TaskPriority? = nil,
        asyncFunc: @escaping () async throws -> Output
    ) -> AnyPublisher<Output, Failure> {
        Deferred {
            return create { promise in
                let task = Task(priority: priority) {
                    do {
                        let result = try await asyncFunc()
                        promise(.send(result))
                        promise(.completed)
                    } catch {
                        promise(.failure(error))
                    }
                }
                return AnyCancellable {
                    task.cancel()
                }
            }
        }
        .eraseToAnyPublisher()
    }
}
