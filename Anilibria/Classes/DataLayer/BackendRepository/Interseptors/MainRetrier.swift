import Foundation
import Combine

/// Original request + at most two retries. Only transient transport/server failures can retry.
enum NetworkRetryPolicy {
    static func permits(_ error: Error, retryNumber: Int) -> Bool {
        guard retryNumber < 2 else { return false }
        if case let AppError.network(code) = error { return (500..<600).contains(code) || code == 429 }
        if let error = error as? URLError {
            return [.timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(error.code)
        }
        return false
    }
}

final class MainRetrier: LoadRetrier {
    weak var sessionService: SessionService?
    private let appConfig: AppConfigurationRepository
    private let requests = InFlightSubscriptions()

    init(appConfig: AppConfigurationRepository) { self.appConfig = appConfig }

    func need(retry request: any BackendAPIRequest, baseURL: URL?, error: Error,
              retryNumber: Int, completion: @escaping RetryCompletion) {
        if case let AppError.network(code) = error, code == 401 || code == 403 {
            DispatchQueue.main.async { [weak self] in self?.sessionService?.forceLogout() }
            completion(false)
            return
        }
        guard NetworkRetryPolicy.permits(error, retryNumber: retryNumber) else { completion(false); return }
        let publisher = appConfig.updateBaseUrl(baseURL)
            .delay(for: .seconds(retryNumber == 0 ? 0.5 : 1), scheduler: DispatchQueue.main)
            .map { _ in true }.replaceError(with: false).prefix(1)
        requests.subscribe(publisher, receiveValue: completion)
    }
}
