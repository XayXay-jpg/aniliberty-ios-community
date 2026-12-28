import Combine
import Foundation

/// Completion means every eligible episode was enqueued, not that media has finished downloading.
enum HLSDownloadBatch {
    static func enqueue(
        _ episodes: [PlaylistItem],
        state: @escaping (String) -> HLSDownloadState,
        start: @escaping (PlaylistItem) -> AnyPublisher<Void, AppError>
    ) -> AnyPublisher<Void, AppError> {
        var seen = Set<String>()
        let candidates = episodes.filter { seen.insert($0.id).inserted }
        return candidates.publisher.setFailureType(to: AppError.self)
            .flatMap(maxPublishers: .max(1)) { episode -> AnyPublisher<Void, AppError> in
                let current = state(episode.id)
                if current.isDownloaded || current.isDownloading {
                    return Just(()).setFailureType(to: AppError.self).eraseToAnyPublisher()
                }
                return start(episode)
            }
            .collect().map { _ in () }.eraseToAnyPublisher()
    }
}
