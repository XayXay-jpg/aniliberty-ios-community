import Combine
import Foundation
import Network

final class AppConnectivity {
    static let shared = AppConnectivity(monitor: NWPathMonitor())

    private let monitor: NWPathMonitor?
    private let offline = CurrentValueSubject<Bool?, Never>(nil)

    // A VPN can change the route while both paths remain satisfied.
    // Feed failures are not path changes, so keep these events separate.
    private let path = CurrentValueSubject<Bool?, Never>(nil)
    var pathAvailability: AnyPublisher<Bool, Never> {
        path.compactMap { $0 }.eraseToAnyPublisher()
    }

    // Wait for the first path callback. The initial currentPath can still be unsatisfied.
    var offlineChanges: AnyPublisher<Bool, Never> {
        offline.compactMap { $0 }.removeDuplicates().eraseToAnyPublisher()
    }

    var initialTab: AnyPublisher<MenuItemType, Never> {
        offlineChanges.prefix(1).map { $0 ? .downloads : .feed }.eraseToAnyPublisher()
    }

    init(monitor: NWPathMonitor?) {
        self.monitor = monitor
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-simulateOfflineLaunch") {
            offline.send(true)
            return
        }
        #endif
        monitor?.pathUpdateHandler = { [weak self] path in
            self?.path.send(path.status == .satisfied)
            self?.setOffline(path.status == .unsatisfied)
        }
        monitor?.start(queue: .main)
    }

    deinit { monitor?.cancel() }

    func setOffline(_ value: Bool) {
        offline.send(value)
    }

    // Wi-Fi can be connected while the first feed request has no route to the internet.
    func handleFeedFailure(_ error: Error) -> Bool {
        if case let AppError.other(underlying) = error { return handleFeedFailure(underlying) }
        guard let error = error as? URLError,
              [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
               .internationalRoamingOff, .dnsLookupFailed, .cannotFindHost,
               .cannotConnectToHost, .timedOut].contains(error.code) else { return false }
        setOffline(true)
        return true
    }
}
