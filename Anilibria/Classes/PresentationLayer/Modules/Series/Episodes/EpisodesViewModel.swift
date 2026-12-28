//
//  EpisodesViewModel.swift
//  Anilibria
//
//  Created by Ivan Morozov on 28.11.2025.
//  Copyright © 2025 Иван Морозов. All rights reserved.
//

import Foundation
import Combine
import DITranquillity

class EpisodesViewModel {
    private var series: Series?
    private var userID: Int?
    private var reversed: Bool = false

    private var episodeIndexes: [String: Int] = [:]
    private var searchQuery: String = ""
    private var searchGeneration = UUID()
    private var seriesGeneration = UUID()

    let items = CurrentValueSubject<[EpisodeViewModel]?, Never>(nil)
    private var list: [EpisodeViewModel] = [] {
        didSet {
            isEmpty = list.isEmpty
        }
    }
    
    @Published private(set) var isEmpty: Bool = true
    @Published private(set) var activeEpisode: PlaylistItem?

    private let playerService: PlayerService
    private let downloadService: HLSDownloadService
    private var playerBag = Set<AnyCancellable>()
    private var updatesBag = Set<AnyCancellable>()
    private var downloadBag = Set<AnyCancellable>()

    var playHandler: ((PlaylistItem) -> Void)?
    var showOptionsHandler: (([ChoiceGroup]) -> Void)?

    init(playerService: PlayerService,
         downloadService: HLSDownloadService = HLSDownloadServiceImp.shared) {
        self.playerService = playerService
        self.downloadService = downloadService
    }

    func set(series: Series, userID: Int?) {
        dispatchPrecondition(condition: .onQueue(.main))
        seriesGeneration = UUID()
        searchGeneration = UUID()
        episodeIndexes.removeAll()
        list.removeAll()
        self.userID = userID
        self.series = series
        loadTimeCodes()
        observeDownloads()
    }

    private func loadTimeCodes() {
        guard let series else { return }
        playerBag.removeAll()
        let generation = seriesGeneration
        playerService.getTimeCodes(userID: userID, episodeIDs: series.playlist.map(\.id))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] data in
                guard let self, self.seriesGeneration == generation else { return }
                episodeIndexes.removeAll()
                list = series.playlist.reversed().enumerated().map { offset, item in
                    self.episodeIndexes[item.id] = offset
                    return EpisodeViewModel(
                        item: item,
                        timecode: data[item.id, default: .init(episodeID: item.id)],
                        downloadState: self.downloadService.state(for: item.id, seriesID: series.id),
                        didTapOnWatched: { [weak self] in self?.toggle(watching: $0) },
                        didTapOnDownload: { [weak self] in self?.handleDownload(for: $0) }
                    )
                }
                items.value = list
                updateActive()
                observeDownloads()
                search(query: searchQuery)
            }.store(in: &playerBag)

        let timecodesUpdates = playerService.observeTimecodesUpdates()
            .filter { [series] in $0.seriesID == series.id }
            .receive(on: DispatchQueue.main)
            .map { [weak self] data -> Void in
                guard let self, self.seriesGeneration == generation else { return }
                data.timeCodes.forEach {
                    if let index = self.episodeIndexes[$0.episodeID], self.list.indices.contains(index) {
                        self.list[index].timecode = $0
                    }
                }
            }
            .receive(on: DispatchQueue.main)
            .share()

        timecodesUpdates.sink { [weak self] in
            guard let self else { return }
            search(query: searchQuery)
        }
        .store(in: &playerBag)

        Publishers.CombineLatest(
            timecodesUpdates,
            playerService.observeHistoryUpdates()
                .filter { [series] in $0.seriesID == series.id }
        ).sink { [weak self] _, _ in
            self?.updateActive()
        }.store(in: &playerBag)
    }

    func search(query: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        searchQuery = query.lowercased()
        searchGeneration = UUID()
        let generation = searchGeneration
        let query = searchQuery
        // Copy values before leaving main; never read live mutable models from the worker.
        let snapshot = list
        let isReversed = reversed
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let filtered = query.isEmpty ? snapshot : snapshot.filter { $0.fullName.lowercased().contains(query) }
            let result = isReversed ? Array(filtered.reversed()) : filtered
            DispatchQueue.main.async { [weak self] in
                guard let self, self.searchGeneration == generation else { return }
                self.items.send(result)
            }
        }
    }

    func play(item: EpisodeViewModel) {
        self.playHandler?(item.item)
    }

    func toggleDirection() {
        reversed.toggle()
        search(query: searchQuery)
    }

    private func observeDownloads() {
        guard let series else { return }
        downloadBag.removeAll()
        for item in series.playlist {
            downloadService.observeState(for: item.id, seriesID: series.id)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in
                    guard let self, let index = self.episodeIndexes[item.id], self.list.indices.contains(index) else { return }
                    if self.list[index].downloadState != state {
                        self.list[index].downloadState = state
                        self.search(query: self.searchQuery)
                    }
                }
                .store(in: &downloadBag)
        }
    }

    func handleDownload(for episode: EpisodeViewModel) {
        guard let series else { return }
        switch episode.downloadState {
        case .notDownloaded, .failed:
            let quality = playerService.fetchSettings().quality
            downloadService.download(episode: episode.item, series: series, preferredQuality: quality)
                .sink(onError: { [weak self] error in
                    let item = ChoiceItem(value: "error", title: error.message, isSelected: false) { _ in true }
                    self?.showOptionsHandler?([ChoiceGroup(title: L10n.Alert.Title.error, items: [item])])
                })
                .store(in: &downloadBag)
        case .queued, .downloading:
            let cancelItem = ChoiceItem(value: "cancel", title: L10n.Buttons.cancel, isSelected: false) { [weak self] _ in
                self?.downloadService.cancel(seriesID: series.id, episodeID: episode.item.id)
                return true
            }
            showOptionsHandler?([ChoiceGroup(title: episode.fullName, items: [cancelItem])])
        case .completed:
            let deleteItem = ChoiceItem(value: "delete", title: "Удалить скачанную серию", isSelected: false) { [weak self] _ in
                self?.downloadService.delete(seriesID: series.id, episodeID: episode.item.id)
                return true
            }
            showOptionsHandler?([ChoiceGroup(title: episode.fullName, items: [deleteItem])])
        }
    }

    func downloadAll() {
        guard let series else { return }
        downloadService.downloadAll(series: series, preferredQuality: playerService.fetchSettings().quality)
            .sink(onError: { [weak self] error in
                let item = ChoiceItem(value: "error", title: error.message, isSelected: false) { _ in true }
                self?.showOptionsHandler?([ChoiceGroup(title: L10n.Alert.Title.error, items: [item])])
            }).store(in: &downloadBag)
    }

    func deleteAllDownloads() {
        guard let series else { return }
        downloadService.deleteAll(seriesID: series.id)
    }

    func showOptions() {
        let watchItems: [ChoiceItem] = [true, false].map {
            ChoiceItem(
                value: $0,
                title: $0 ? L10n.Common.watchAll : L10n.Common.unwatchAll,
                isSelected: false,
                didSelect: { [weak self] item in
                    self?.setAllAsWatched(isWatched: item)
                    return true
                }
            )
        }

        let downloadGroup = ChoiceGroup(title: "Просмотр", items: watchItems)

        let downloadAllItem = ChoiceItem(value: "download_all", title: "Скачать все серии", isSelected: false) { [weak self] _ in
            self?.downloadAll()
            return true
        }
        let deleteAllItem = ChoiceItem(value: "delete_all", title: "Удалить скачанные серии", isSelected: false) { [weak self] _ in
            self?.deleteAllDownloads()
            return true
        }

        let offlineGroup = ChoiceGroup(title: "Офлайн", items: [downloadAllItem, deleteAllItem])
        showOptionsHandler?([downloadGroup, offlineGroup])
    }

    private func setAllAsWatched(isWatched: Bool) {
        guard let series, !list.isEmpty else { return }
        playerService.set(
            timeCodes: list.lazy
                .filter { $0.timecode.isWatched != isWatched }
                .map { $0.toggleWatching().timecode },
            series: series,
            userID: userID
        )
    }

    private func toggle(watching episode: EpisodeViewModel) {
        guard let series else { return }
        playerService.set(
            timeCodes: [episode.toggleWatching().timecode],
            series: series,
            userID: userID
        )
    }


    private func updateActive() {
        guard let series else { return }
        let activeIndex = playerService.getActiveEpisodeID(for: series).flatMap({ id in
            list.firstIndex(where: { $0.item.id == id })
        }) ?? list.count - 1

        guard activeIndex > -1 else {
            activeEpisode = nil
            return
        }

        func searchActual(with index: Int) -> EpisodeViewModel {
            let target = list[index]
            if index == 0 || !target.timecode.isWatched {
                return target
            }
            return searchActual(with: index - 1)
        }

        activeEpisode = searchActual(with: activeIndex).item
    }
}

private extension EpisodeViewModel {
    func toggleWatching() -> EpisodeViewModel {
        var result = self
        result.timecode.isWatched.toggle()
        if result.timecode.isWatched {
            result.timecode.time = max(result.item.duration - 1, 0)
        } else {
            result.timecode.time = 0
        }
        return result
    }
}

private extension HistoryUpdates {
    var seriesID: Int {
        switch self {
        case .added(let series), .removed(let series):
            return series.id
        }
    }
}
