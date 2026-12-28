//
//  HLSDownloadService.swift
//  Anilibria
//
//  Created by Antigravity on 27.09.2026.
//

import AVFoundation
import Combine
import DITranquillity
import Foundation
import UIKit

final class HLSDownloadServicePart: DIPart {
    static func load(container: DIContainer) {
        container.register { HLSDownloadServiceImp.shared }
            .as(HLSDownloadService.self)
            .lifetime(.single)
    }
}

public protocol HLSDownloadService: AnyObject {
    var backgroundSessionCompletionHandler: (() -> Void)? { get set }

    func state(for episodeID: String) -> HLSDownloadState
    func state(for episodeID: String, seriesID: Int?) -> HLSDownloadState
    func observeState(for episodeID: String) -> AnyPublisher<HLSDownloadState, Never>
    func observeState(for episodeID: String, seriesID: Int?) -> AnyPublisher<HLSDownloadState, Never>
    func observeAllItems() -> AnyPublisher<[OfflineEpisodeItem], Never>
    func observeGroupedDownloads() -> AnyPublisher<[DownloadedSeriesGroup], Never>

    func download(
        episode: PlaylistItem,
        series: Series,
        preferredQuality: VideoQuality
    ) -> AnyPublisher<Void, AppError>

    func downloadAll(
        series: Series,
        preferredQuality: VideoQuality
    ) -> AnyPublisher<Void, AppError>

    func cancel(episodeID: String)
    func cancel(seriesID: Int, episodeID: String)
    func cancelAll(seriesID: Int)
    func delete(episodeID: String)
    func delete(seriesID: Int, episodeID: String)
    func deleteAll(seriesID: Int)
    func markAssetUnavailable(episodeID: String, seriesID: Int?, message: String)
    func localAssetURL(for episodeID: String) -> URL?
    func localAssetURL(for episodeID: String, seriesID: Int?) -> URL?
    func allDownloadedItems() -> [OfflineEpisodeItem]
    func totalDiskUsage() -> Int64
}

extension HLSDownloadService {
    public func markAssetUnavailable(episodeID: String, message: String) {
        markAssetUnavailable(episodeID: episodeID, seriesID: nil, message: message)
    }

    public func state(for episodeID: String) -> HLSDownloadState {
        state(for: episodeID, seriesID: nil)
    }

    public func observeState(for episodeID: String) -> AnyPublisher<HLSDownloadState, Never> {
        observeState(for: episodeID, seriesID: nil)
    }

    public func cancel(episodeID: String) {
        cancel(seriesID: 0, episodeID: episodeID)
    }

    public func delete(episodeID: String) {
        delete(seriesID: 0, episodeID: episodeID)
    }

    public func localAssetURL(for episodeID: String) -> URL? {
        localAssetURL(for: episodeID, seriesID: nil)
    }
}

public final class HLSDownloadServiceImp: NSObject, HLSDownloadService, AVAssetDownloadDelegate {
    public static let shared = HLSDownloadServiceImp()

    private let sessionIdentifier = "top.anilibria.hls.download.session"
    private var downloadSession: AVAssetDownloadURLSession!
    private let storage = HLSDownloadStorage(loadAsynchronously: true)

    public var backgroundSessionCompletionHandler: (() -> Void)? {
        didSet {
            if backgroundSessionCompletionHandler != nil {
                DispatchQueue.main.async { [weak self] in self?.finishBackgroundEventsIfReady() }
            }
        }
    }

    struct TaskContext: Codable {
        let episodeID: String
        let seriesID: Int
        let seriesTitle: String
        let episodeTitle: String
        let ordinal: Double?
        let quality: String
        let previewURL: URL?
        let posterURL: URL?
        let totalEpisodesCount: Int?
        var timing: EpisodeTiming?

        var storageKey: String {
            HLSDownloadStorage.itemKey(seriesID: seriesID, episodeID: episodeID)
        }
    }

    private var activeTasks: [AVAssetDownloadTask: TaskContext] = [:]
    private struct Retry {
        let id = UUID()
        let source: URL
        let context: TaskContext
    }
    private var retryQueue: [Retry] = []
    private var retryWorker: Task<Void, Never>?
    private var imports: [AVAssetDownloadTask: HLSStagingServer] = [:]
    private var failedTasks: [String: TaskContext] = [:]
    private var states: [String: HLSDownloadState] = [:]
    private var completedLocations: [Int: URL] = [:]
    private var finalizations: [String: UUID] = [:]
    private var pendingFileOperations = 0
    private var storageReady = false
    private var tasksReady = false
    private let recoveryReady = CurrentValueSubject<Bool, Never>(false)
    private let stateSubject = PassthroughSubject<(String, HLSDownloadState), Never>()
    private let itemsSubject = CurrentValueSubject<[OfflineEpisodeItem], Never>([])
    private let groupedDownloadsSubject = CurrentValueSubject<[DownloadedSeriesGroup], Never>([])

    private override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: sessionIdentifier)
        config.isDiscretionary = false
        config.timeoutIntervalForRequest = 30
        config.sessionSendsLaunchEvents = true
        config.shouldUseExtendedBackgroundIdleMode = true

        self.downloadSession = AVAssetDownloadURLSession(
            configuration: config,
            assetDownloadDelegate: self,
            delegateQueue: OperationQueue.main
        )

        storage.whenReady { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for item in self.storage.getAllItems() where self.states[item.storageKey] == nil {
                    self.update(state: item.state, for: item.episodeID, seriesID: item.seriesID)
                }
                self.itemsSubject.send(self.storage.getAllItems())
                self.notifyGroupedDownloadsChanged()
                self.storageReady = true
                self.recoveryReady.send(self.tasksReady)
            }
        }

        downloadSession.getAllTasks { [weak self] tasks in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                for case let task as AVAssetDownloadTask in tasks where task.state == .running || task.state == .suspended {
                    guard self.context(for: task) != nil else { continue }
                    if task.state == .suspended { task.resume() }
                }
                self.notifyGroupedDownloadsChanged()
                self.tasksReady = true
                self.recoveryReady.send(self.storageReady)
            }
        }
    }

    // Background delegate events can arrive before getAllTasks, including for
    // completed tasks that are no longer in that snapshot.
    private func context(for task: AVAssetDownloadTask) -> TaskContext? {
        if let context = activeTasks[task] { return context }
        guard let data = task.taskDescription?.data(using: .utf8),
              let context = try? JSONDecoder().decode(TaskContext.self, from: data),
              !storage.hasItem(for: context.seriesID, episodeID: context.episodeID) else { return nil }
        activeTasks[task] = context
        update(state: .downloading(progress: 0), for: context.episodeID, seriesID: context.seriesID)
        return context
    }

    // MARK: - State Observation

    public func state(for episodeID: String, seriesID: Int?) -> HLSDownloadState {
        if !Thread.isMainThread { return DispatchQueue.main.sync { self.state(for: episodeID, seriesID: seriesID) } }
        let key = seriesID.map { HLSDownloadStorage.itemKey(seriesID: $0, episodeID: episodeID) } ?? episodeID
        let item = seriesID.map { storage.getItem(for: $0, episodeID: episodeID) } ?? storage.getItem(for: episodeID)
        let localURL = seriesID.map { storage.localAssetURL(seriesID: $0, episodeID: episodeID) } ?? storage.localAssetURL(for: episodeID)
        if states[key] == .completed, localURL == nil {
            let missing = HLSDownloadState.failed(message: "Файл серии отсутствует. Скачайте её повторно.")
            states[key] = missing
            return missing
        }
        if let current = states[key] { return current }
        if let item { return item.state }
        return .notDownloaded
    }

    public func observeState(for episodeID: String, seriesID: Int?) -> AnyPublisher<HLSDownloadState, Never> {
        if !Thread.isMainThread { return DispatchQueue.main.sync { self.observeState(for: episodeID, seriesID: seriesID) } }
        let initial = Just(state(for: episodeID, seriesID: seriesID))
        let targetKey = seriesID.map { HLSDownloadStorage.itemKey(seriesID: $0, episodeID: episodeID) } ?? episodeID
        let updates = stateSubject.filter { $0.0 == targetKey }.map { $0.1 }
        return initial.merge(with: updates).removeDuplicates().eraseToAnyPublisher()
    }

    public func observeAllItems() -> AnyPublisher<[OfflineEpisodeItem], Never> {
        itemsSubject.eraseToAnyPublisher()
    }

    public func allDownloadedItems() -> [OfflineEpisodeItem] {
        if !Thread.isMainThread { return DispatchQueue.main.sync { self.allDownloadedItems() } }
        return storage.getAllItems().map { item in
            var item = item
            item.state = states[item.storageKey] ?? item.state
            return item
        }
    }

    public func totalDiskUsage() -> Int64 {
        storage.totalDiskUsage()
    }

    public func markAssetUnavailable(episodeID: String, seriesID: Int?, message: String) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.markAssetUnavailable(episodeID: episodeID, seriesID: seriesID, message: message) }
            return
        }
        let stored = seriesID.map { storage.getItem(for: $0, episodeID: episodeID) } ?? storage.getItem(for: episodeID)
        guard var item = stored, !state(for: episodeID, seriesID: item.seriesID).isDownloading else { return }
        item.state = .failed(message: message)
        update(state: item.state, for: episodeID, seriesID: item.seriesID)
        itemsSubject.send(allDownloadedItems())
        notifyGroupedDownloadsChanged()
        storage.save(item: item) { error in
            if let error { PlaybackDiagnostics.record("offline invalidation save failed code=\((error as NSError).code)") }
        }
    }

    public func localAssetURL(for episodeID: String, seriesID: Int?) -> URL? {
        guard state(for: episodeID, seriesID: seriesID).isDownloaded else { return nil }
        if let seriesID { return storage.localAssetURL(seriesID: seriesID, episodeID: episodeID) }
        return storage.localAssetURL(for: episodeID)
    }

    // MARK: - Download Action

    public func download(
        episode: PlaylistItem,
        series: Series,
        preferredQuality: VideoQuality
    ) -> AnyPublisher<Void, AppError> {
        return Deferred { [weak self] () -> AnyPublisher<Void, AppError> in
            guard let self else {
                return Fail(error: AppError.plain(message: "Service deallocated")).eraseToAnyPublisher()
            }

            guard self.recoveryReady.value else {
                return self.recoveryReady.filter { $0 }.prefix(1)
                    .setFailureType(to: AppError.self)
                    .flatMap { _ in self.download(episode: episode, series: series, preferredQuality: preferredQuality) }
                    .eraseToAnyPublisher()
            }
            let state = self.state(for: episode.id, seriesID: series.id)
            guard !state.isDownloaded, !state.isDownloading else {
                return Just(()).setFailureType(to: AppError.self).eraseToAnyPublisher()
            }

            guard self.storage.hasEnoughFreeSpace() else {
                return Fail(error: AppError.plain(message: L10n.Error.notEnoughStorage)).eraseToAnyPublisher()
            }

            guard let quality = episode.downloadQuality(preferred: preferredQuality),
                  let streamURL = episode.video[quality] else {
                return Fail(error: AppError.plain(message: "Нет доступной ссылки для скачивания серии.")).eraseToAnyPublisher()
            }

            let context = TaskContext(
                episodeID: episode.id,
                seriesID: series.id,
                seriesTitle: series.name?.main ?? "Сериал",
                episodeTitle: episode.title ?? episode.episode ?? "Эпизод",
                ordinal: episode.ordinal,
                quality: quality.name,
                previewURL: episode.preview,
                posterURL: series.poster,
                totalEpisodesCount: series.episodesTotal ?? series.playlist.count,
                timing: EpisodeTiming(episode)
            )

            guard self.startDownload(from: streamURL, context: context) else {
                return Fail(error: AppError.plain(message: "Не удалось создать задачу скачивания.")).eraseToAnyPublisher()
            }

            return Just(()).setFailureType(to: AppError.self).eraseToAnyPublisher()
        }.subscribe(on: DispatchQueue.main).receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }

    private func startDownload(from url: URL, context: TaskContext, server: HLSStagingServer? = nil) -> Bool {
        guard let data = try? JSONEncoder().encode(context),
              let task = downloadSession.makeAssetDownloadTask(
                asset: AVURLAsset(url: url),
                assetTitle: "\(context.seriesTitle) - \(context.episodeTitle)",
                assetArtworkData: nil,
                options: [AVAssetDownloadTaskMinimumRequiredMediaBitrateKey: 0]
              ) else { return false }
        task.taskDescription = String(decoding: data, as: UTF8.self)
        failedTasks.removeValue(forKey: context.storageKey)
        imports[task] = server
        activeTasks[task] = context
        update(state: .downloading(progress: server == nil ? 0 : 0.95), for: context.episodeID, seriesID: context.seriesID)
        notifyGroupedDownloadsChanged()
        task.resume()
        if HLSCDNDownload.allows(url) {
            // The background session may spend minutes in TLS before reporting its
            // first error. Don't interrupt an active transfer or a scheduled batch.
            DispatchQueue.main.asyncAfter(deadline: .now() + 35) { [weak self, weak task] in
                guard let self, let task, task.state == .running,
                      UIApplication.shared.applicationState != .background,
                      self.activeTasks.count == 1, self.retryQueue.isEmpty,
                      self.activeTasks[task] != nil, self.completedLocations[task.taskIdentifier] == nil,
                      self.states[context.storageKey] == .downloading(progress: 0) else { return }
                task.taskDescription = nil
                task.cancel()
                self.queueRetry(task, context: context)
            }
        }
        return true
    }

    private func queueRetry(_ task: AVAssetDownloadTask, context: TaskContext) {
        activeTasks.removeValue(forKey: task)
        retryQueue.append(Retry(source: task.urlAsset.url, context: context))
        update(state: .queued, for: context.episodeID, seriesID: context.seriesID)
        notifyGroupedDownloadsChanged()
        startNextRetry()
    }

    // Only one episode stages at a time, even when a whole season loses its connection.
    private func startNextRetry() {
        guard retryWorker == nil, let retry = retryQueue.first else { return }
        let context = retry.context
        retryWorker = Task { @MainActor in
            defer {
                if self.retryQueue.first?.id == retry.id {
                    self.retryQueue.removeFirst()
                    self.retryWorker = nil
                    self.startNextRetry()
                }
            }
            do {
                let server = try HLSStagingServer()
                try await HLSCDNDownload().stage(retry.source, in: server.directory) { progress in
                    DispatchQueue.main.async {
                        guard self.retryQueue.first?.id == retry.id else { return }
                        self.update(state: .downloading(progress: progress * 0.95), for: context.episodeID, seriesID: context.seriesID)
                        self.notifyGroupedDownloadsChanged()
                    }
                }
                try Task.checkCancellation()
                let url = try await server.start()
                try Task.checkCancellation()
                guard self.startDownload(from: url, context: context, server: server) else {
                    throw URLError(.cannotCreateFile)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.failedTasks[context.storageKey] = context
                self.update(state: .failed(message: error.localizedDescription), for: context.episodeID, seriesID: context.seriesID)
                self.notifyGroupedDownloadsChanged()
            }
        }
    }

    public func cancel(seriesID: Int, episodeID: String) {
        if !Thread.isMainThread { DispatchQueue.main.async { self.cancel(seriesID: seriesID, episodeID: episodeID) }; return }
        let tasks = activeTasks.filter { $0.value.episodeID == episodeID && (seriesID == 0 || $0.value.seriesID == seriesID) }
        for context in tasks.values { finalizations.removeValue(forKey: context.storageKey) }
        let retries = retryQueue.filter {
            $0.context.episodeID == episodeID && (seriesID == 0 || $0.context.seriesID == seriesID)
        }
        if let first = retryQueue.first, retries.contains(where: { $0.id == first.id }) {
            retryWorker?.cancel()
            retryWorker = nil
        }
        retryQueue.removeAll { queued in retries.contains { $0.id == queued.id } }
        for (task, _) in tasks {
            imports.removeValue(forKey: task)
            task.taskDescription = nil
            task.cancel()
            activeTasks.removeValue(forKey: task)
            if let location = completedLocations.removeValue(forKey: task.taskIdentifier) {
                discardUnindexedPackage(at: location)
            }
        }
        startNextRetry()
        if seriesID == 0 {
            for context in Array(tasks.values) + retries.map(\.context) { update(state: .notDownloaded, for: episodeID, seriesID: context.seriesID) }
        }
        update(state: .notDownloaded, for: episodeID, seriesID: seriesID == 0 ? nil : seriesID)
        notifyGroupedDownloadsChanged()
    }

    public func cancelAll(seriesID: Int) {
        if !Thread.isMainThread { DispatchQueue.main.async { self.cancelAll(seriesID: seriesID) }; return }
        let episodes = Set((Array(activeTasks.values) + retryQueue.map(\.context)).filter { $0.seriesID == seriesID }.map(\.episodeID))
        for episodeID in episodes { cancel(seriesID: seriesID, episodeID: episodeID) }
    }

    public func delete(seriesID: Int, episodeID: String) {
        if !Thread.isMainThread { DispatchQueue.main.async { self.delete(seriesID: seriesID, episodeID: episodeID) }; return }
        let resolvedSeriesID = seriesID == 0
            ? storage.getItem(for: episodeID)?.seriesID ?? failedTasks.values.first { $0.episodeID == episodeID }?.seriesID
            : seriesID
        if let resolvedSeriesID {
            failedTasks.removeValue(forKey: HLSDownloadStorage.itemKey(seriesID: resolvedSeriesID, episodeID: episodeID))
        }
        cancel(seriesID: resolvedSeriesID ?? 0, episodeID: episodeID)
        storage.remove(episodeID: episodeID, seriesID: resolvedSeriesID) { [weak self] error in
            guard let self else { return }
            if let error { self.update(state: .failed(message: error.localizedDescription), for: episodeID, seriesID: resolvedSeriesID) }
            self.itemsSubject.send(self.storage.getAllItems())
            self.notifyGroupedDownloadsChanged()
        }
    }

    public func deleteAll(seriesID: Int) {
        if !Thread.isMainThread { DispatchQueue.main.async { self.deleteAll(seriesID: seriesID) }; return }
        for context in failedTasks.values where context.seriesID == seriesID {
            failedTasks.removeValue(forKey: context.storageKey)
            update(state: .notDownloaded, for: context.episodeID, seriesID: seriesID)
        }
        cancelAll(seriesID: seriesID)
        notifyGroupedDownloadsChanged()
        for item in storage.getAllItems() where item.seriesID == seriesID { delete(seriesID: item.seriesID, episodeID: item.episodeID) }
    }

    func restoreMissingTimings(using mainService: MainService) -> AnyCancellable {
        recoveryReady.filter { $0 }.prefix(1)
            .flatMap { [storage] _ in
                Set(storage.getAllItems().filter { $0.isDownloaded && $0.timing == nil && $0.seriesID > 0 }
                    .map(\.seriesID)).publisher
            }
            .flatMap(maxPublishers: .max(2)) { id in
                mainService.series(with: id).catch { _ in Empty<Series, Never>() }
            }
            .sink { [weak self] series in
                self?.storage.restoreMissingTimings(from: series) { [weak self] in
                    guard let self else { return }
                    self.itemsSubject.send(self.storage.getAllItems())
                    self.notifyGroupedDownloadsChanged()
                }
            }
    }

    public func observeGroupedDownloads() -> AnyPublisher<[DownloadedSeriesGroup], Never> {
        groupedDownloadsSubject.eraseToAnyPublisher()
    }

    private func notifyGroupedDownloadsChanged() {
        let completedItems = storage.getAllItems()
        var allItemsMap: [String: OfflineEpisodeItem] = [:]

        for item in completedItems {
            var completedItem = item
            completedItem.state = states[item.storageKey] ?? item.state
            allItemsMap[item.storageKey] = completedItem
        }

        // Keep failed transfers visible even if no package was saved.
        for context in Array(activeTasks.values) + retryQueue.map(\.context) + failedTasks.values {
            let currentState = states[context.storageKey] ?? .queued
            if var existing = allItemsMap[context.storageKey] {
                existing.state = currentState
                allItemsMap[context.storageKey] = existing
            } else {
                let activeItem = OfflineEpisodeItem(
                    episodeID: context.episodeID,
                    seriesID: context.seriesID,
                    seriesTitle: context.seriesTitle,
                    episodeTitle: context.episodeTitle,
                    ordinal: context.ordinal,
                    relativePath: storage.relativePath(seriesID: context.seriesID, episodeID: context.episodeID),
                    sizeBytes: 0,
                    quality: context.quality,
                    downloadedAt: Date(),
                    previewURL: context.previewURL,
                    posterURL: context.posterURL,
                    totalEpisodesCount: context.totalEpisodesCount,
                    state: currentState
                )
                allItemsMap[context.storageKey] = activeItem
            }
        }

        let allItems = Array(allItemsMap.values)
        let grouped = Dictionary(grouping: allItems, by: { $0.seriesID })

        let result = grouped.map { (seriesID, episodes) -> DownloadedSeriesGroup in
            let sortedEpisodes = episodes.sorted { ($0.ordinal ?? 0) < ($1.ordinal ?? 0) }
            let first = sortedEpisodes.first
            return DownloadedSeriesGroup(
                seriesID: seriesID,
                seriesTitle: first?.seriesTitle ?? "Сериал",
                posterURL: first?.posterURL,
                totalEpisodesCount: first?.totalEpisodesCount,
                episodes: sortedEpisodes
            )
        }.sorted { g1, g2 in
            if g1.isDownloading != g2.isDownloading {
                return g1.isDownloading && !g2.isDownloading
            }
            let date1 = g1.episodes.compactMap { $0.downloadedAt }.max() ?? Date.distantPast
            let date2 = g2.episodes.compactMap { $0.downloadedAt }.max() ?? Date.distantPast
            return date1 > date2
        }

        groupedDownloadsSubject.send(result)
    }

    public func downloadAll(
        series: Series,
        preferredQuality: VideoQuality
    ) -> AnyPublisher<Void, AppError> {
        Deferred { [weak self] () -> AnyPublisher<Void, AppError> in
            guard let self else { return Fail(error: AppError.plain(message: "Service deallocated")).eraseToAnyPublisher() }
            return HLSDownloadBatch.enqueue(series.playlist, state: { self.state(for: $0, seriesID: series.id) }) { episode in
                self.download(episode: episode, series: series, preferredQuality: preferredQuality)
            }
        }.subscribe(on: DispatchQueue.main).receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }

    private func update(state: HLSDownloadState, for episodeID: String, seriesID: Int? = nil) {
        if let seriesID {
            let key = HLSDownloadStorage.itemKey(seriesID: seriesID, episodeID: episodeID)
            states[key] = state
            stateSubject.send((key, state))
        }
        states[episodeID] = state
        stateSubject.send((episodeID, state))
    }

    // MARK: - AVAssetDownloadDelegate

    public func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard context(for: assetDownloadTask) != nil else { return }
        // AVFoundation owns this package. Persist its location only after successful completion.
        completedLocations[assetDownloadTask.taskIdentifier] = location
    }

    public func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didLoad timeRange: CMTimeRange,
        totalTimeRangesLoaded loadedTimeRanges: [NSValue],
        timeRangeExpectedToLoad: CMTimeRange
    ) {
        guard let context = context(for: assetDownloadTask) else { return }
        var loadedDuration: Double = 0
        for value in loadedTimeRanges {
            let range = value.timeRangeValue
            loadedDuration += CMTimeGetSeconds(range.duration)
        }
        let totalDuration = CMTimeGetSeconds(timeRangeExpectedToLoad.duration)
        if totalDuration.isFinite, totalDuration > 0, loadedDuration.isFinite {
            let fraction = min(max(loadedDuration / totalDuration, 0.0), 1.0)
            let progress = imports[assetDownloadTask] == nil ? fraction : 0.95 + 0.05 * fraction
            let previousProgress = states[context.storageKey]?.progress ?? -1
            if abs(progress - previousProgress) >= 0.01 || progress == 1.0 {
                update(state: .downloading(progress: progress), for: context.episodeID, seriesID: context.seriesID)
                notifyGroupedDownloadsChanged()
            }
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let downloadTask = task as? AVAssetDownloadTask,
              let context = context(for: downloadTask) else { return }

        let location = completedLocations.removeValue(forKey: downloadTask.taskIdentifier)
        imports.removeValue(forKey: downloadTask)
        if let error = error as? NSError {
            if let location { discardUnindexedPackage(at: location) }
            if HLSCDNDownload.isTransient(error), HLSCDNDownload.allows(downloadTask.urlAsset.url) {
                queueRetry(downloadTask, context: context)
                return
            }
            activeTasks.removeValue(forKey: downloadTask)
            if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled {
                update(state: .notDownloaded, for: context.episodeID, seriesID: context.seriesID)
            } else {
                failedTasks[context.storageKey] = context
                update(state: .failed(message: error.localizedDescription), for: context.episodeID, seriesID: context.seriesID)
            }
            notifyGroupedDownloadsChanged()
            return
        }
        guard let location else {
            activeTasks.removeValue(forKey: downloadTask)
            failedTasks[context.storageKey] = context
            update(state: .failed(message: "Система не вернула файл загрузки."), for: context.episodeID, seriesID: context.seriesID)
            notifyGroupedDownloadsChanged()
            return
        }
        let operationID = UUID()
        finalizations[context.storageKey] = operationID
        pendingFileOperations += 1
        storage.performFileOperation { [weak self] in
            guard let self else { return }
            let result: Result<OfflineEpisodeItem, Error>
            do {
                let package = try self.storage.systemPackageInfo(at: location)
                var item = OfflineEpisodeItem(
                    episodeID: context.episodeID, seriesID: context.seriesID,
                    seriesTitle: context.seriesTitle, episodeTitle: context.episodeTitle,
                    ordinal: context.ordinal, relativePath: package.relativePath,
                    sizeBytes: package.sizeBytes, quality: context.quality,
                    previewURL: context.previewURL, posterURL: context.posterURL,
                    totalEpisodesCount: context.totalEpisodesCount, assetLocation: .systemHome
                )
                item.timing = context.timing
                result = .success(item)
            } catch { result = .failure(error) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.finalizations[context.storageKey] == operationID else {
                    self.storage.discardSystemAsset(at: location) { [weak self] in self?.finishFileOperation() }
                    return
                }
                switch result {
                case .failure(let error):
                    self.activeTasks.removeValue(forKey: downloadTask)
                    self.finalizations.removeValue(forKey: context.storageKey)
                    self.discardUnindexedPackage(at: location)
                    self.failedTasks[context.storageKey] = context
                    self.update(state: .failed(message: error.localizedDescription), for: context.episodeID, seriesID: context.seriesID)
                    self.notifyGroupedDownloadsChanged()
                    self.finishFileOperation()
                case .success(let item):
                    self.storage.save(item: item) { [weak self] error in
                        guard let self else { return }
                        guard self.finalizations[context.storageKey] == operationID else {
                            self.storage.remove(episodeID: context.episodeID, seriesID: context.seriesID, expectedRelativePath: item.relativePath) { [weak self] _ in
                                self?.finishFileOperation()
                            }
                            return
                        }
                        defer { self.finishFileOperation() }
                        self.activeTasks.removeValue(forKey: downloadTask)
                        self.finalizations.removeValue(forKey: context.storageKey)
                        if error != nil {
                            self.discardUnindexedPackage(at: location)
                            self.failedTasks[context.storageKey] = context
                        }
                        self.update(state: error.map { .failed(message: $0.localizedDescription) } ?? .completed, for: context.episodeID, seriesID: context.seriesID)
                        self.itemsSubject.send(self.storage.getAllItems())
                        self.notifyGroupedDownloadsChanged()
                    }
                }
            }
        }
    }

    private func discardUnindexedPackage(at location: URL) {
        pendingFileOperations += 1
        storage.discardSystemAsset(at: location) { [weak self] in self?.finishFileOperation() }
    }

    private func finishFileOperation() {
        pendingFileOperations -= 1
        finishBackgroundEventsIfReady()
    }
    private var backgroundEventsFinished = false
    private func finishBackgroundEventsIfReady() {
        guard backgroundEventsFinished, pendingFileOperations == 0, let completion = backgroundSessionCompletionHandler else { return }
        backgroundEventsFinished = false
        backgroundSessionCompletionHandler = nil
        completion()
    }
    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        backgroundEventsFinished = true
        finishBackgroundEventsIfReady()
    }
}

extension PlaylistItem {
    func downloadQuality(preferred: VideoQuality) -> VideoQuality? {
        ([preferred] + supportedQualities()).first { quality in
            guard let url = video[quality] else { return false }
            return url.scheme?.lowercased() == "https" && url.host?.isEmpty == false
        }
    }
}
