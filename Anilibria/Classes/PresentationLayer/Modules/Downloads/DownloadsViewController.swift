//
//  DownloadsViewController.swift
//  Anilibria
//
//  Created by Antigravity on 27.09.2026.
//

import Combine
import Kingfisher
import UIKit

final class DownloadsViewController: BaseViewController, UITableViewDataSource, UITableViewDelegate {
    private let downloadService: HLSDownloadService
    private let mainService: MainService
    private let playerService: PlayerService
    private let menuService: MenuService

    private var cancellables = Set<AnyCancellable>()
    private var groups: [DownloadedSeriesGroup] = []
    private var downloadingSeriesIDs = Set<Int>()

    private let tableView = UITableView(frame: .zero, style: .grouped)
    private let emptyView = UIView()
    private let subtitleLabel = UILabel()
    private let catalogButton = UIButton(type: .system)
    private let headerLabel = UILabel()
    private let clearAllButton = UIButton(type: .system)

    init(
        downloadService: HLSDownloadService = HLSDownloadServiceImp.shared,
        mainService: MainService = MainAppCoordinator.shared.container.resolve(),
        playerService: PlayerService = MainAppCoordinator.shared.container.resolve(),
        menuService: MenuService = MainAppCoordinator.shared.container.resolve()
    ) {
        self.downloadService = downloadService
        self.mainService = mainService
        self.playerService = playerService
        self.menuService = menuService
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        self.title = "Скачанное"
        setupUI()
        bindDownloads()
        AppConnectivity.shared.offlineChanges
            .sink { [weak self] offline in self?.setOffline(offline) }
            .store(in: &cancellables)
    }

    func setOffline(_ offline: Bool) {
        navigationItem.prompt = offline ? "Офлайн-режим" : nil
        catalogButton.isHidden = offline
        subtitleLabel.text = offline
            ? "Подключитесь к интернету, чтобы скачать серии для просмотра офлайн."
            : "Скачивайте любимые аниме целиком или отдельными сериями для просмотра без интернета"
    }

    private func setupUI() {
        view.backgroundColor = UIColor(named: "surfaces/background") ?? .systemBackground

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(DownloadedTitleCell.self, forCellReuseIdentifier: DownloadedTitleCell.reuseIdentifier)
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        setupEmptyView()
        setupHeaderView()
    }

    private func setupHeaderView() {
        let headerView = UIView(frame: CGRect(x: 0, y: 0, width: view.bounds.width, height: 54))
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        headerLabel.textColor = UIColor(named: "text/secondary") ?? .secondaryLabel

        clearAllButton.translatesAutoresizingMaskIntoConstraints = false
        clearAllButton.setTitle("Очистить всё", for: .normal)
        clearAllButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        clearAllButton.tintColor = .systemRed
        clearAllButton.addTarget(self, action: #selector(confirmClearAll), for: .touchUpInside)

        headerView.addSubview(headerLabel)
        headerView.addSubview(clearAllButton)

        NSLayoutConstraint.activate([
            headerLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 16),
            headerLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

            clearAllButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -16),
            clearAllButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor)
        ])

        tableView.tableHeaderView = headerView
    }

    private func setupEmptyView() {
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        emptyView.isHidden = true
        view.addSubview(emptyView)

        let iconContainer = UIView()
        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconContainer.backgroundColor = (UIColor(named: "tint/active") ?? .systemOrange).withAlphaComponent(0.12)
        iconContainer.layer.cornerRadius = 40
        iconContainer.clipsToBounds = true

        let icon = UIImageView(image: UIImage(systemName: "arrow.down.circle"))
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.tintColor = UIColor(named: "tint/active") ?? .systemOrange
        icon.contentMode = .scaleAspectFit
        iconContainer.addSubview(icon)

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "Нет скачанных тайтлов"
        titleLabel.font = .systemFont(ofSize: 19, weight: .bold)
        titleLabel.textColor = UIColor(named: "text/main") ?? .label

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = .systemFont(ofSize: 14, weight: .regular)
        subtitleLabel.textColor = UIColor(named: "text/secondary") ?? .secondaryLabel
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0

        catalogButton.translatesAutoresizingMaskIntoConstraints = false
        catalogButton.setTitle("Перейти в каталог", for: .normal)
        catalogButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .bold)
        catalogButton.tintColor = .white
        catalogButton.backgroundColor = UIColor(named: "tint/active") ?? .systemOrange
        catalogButton.layer.cornerRadius = 12
        catalogButton.contentEdgeInsets = UIEdgeInsets(top: 10, left: 24, bottom: 10, right: 24)
        catalogButton.addTarget(self, action: #selector(navigateToCatalog), for: .touchUpInside)

        emptyView.addSubview(iconContainer)
        emptyView.addSubview(titleLabel)
        emptyView.addSubview(subtitleLabel)
        emptyView.addSubview(catalogButton)

        NSLayoutConstraint.activate([
            emptyView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
            emptyView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            emptyView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32),

            iconContainer.topAnchor.constraint(equalTo: emptyView.topAnchor),
            iconContainer.centerXAnchor.constraint(equalTo: emptyView.centerXAnchor),
            iconContainer.widthAnchor.constraint(equalToConstant: 80),
            iconContainer.heightAnchor.constraint(equalToConstant: 80),

            icon.centerXAnchor.constraint(equalTo: iconContainer.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 44),
            icon.heightAnchor.constraint(equalToConstant: 44),

            titleLabel.topAnchor.constraint(equalTo: iconContainer.bottomAnchor, constant: 18),
            titleLabel.centerXAnchor.constraint(equalTo: emptyView.centerXAnchor),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            subtitleLabel.leadingAnchor.constraint(equalTo: emptyView.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: emptyView.trailingAnchor),

            catalogButton.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 20),
            catalogButton.centerXAnchor.constraint(equalTo: emptyView.centerXAnchor),
            catalogButton.bottomAnchor.constraint(equalTo: emptyView.bottomAnchor),
            catalogButton.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    private func bindDownloads() {
        downloadService.observeGroupedDownloads()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newGroups in
                guard let self else { return }
                self.groups = newGroups
                self.updateUI()
            }
            .store(in: &cancellables)
    }

    private func updateVisibleCells() {
        let totalBytes = downloadService.totalDiskUsage()
        let formattedSize = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        let titlesWord = pluralizeTitles(count: groups.count)
        let activeCount = groups.filter(\.isDownloading).count
        if activeCount > 0 {
            headerLabel.text = "Занято: \(formattedSize) • Загружается тайтлов: \(activeCount)"
        } else {
            headerLabel.text = "Занято: \(formattedSize) • \(groups.count) \(titlesWord)"
        }

        for cell in tableView.visibleCells {
            if let titleCell = cell as? DownloadedTitleCell,
               let indexPath = tableView.indexPath(for: titleCell),
               indexPath.row < groups.count {
                let group = groups[indexPath.row]
                let isDownloadingAll = downloadingSeriesIDs.contains(group.seriesID)
                titleCell.updateProgress(with: group, isDownloadingAll: isDownloadingAll)
            }
        }
    }

    private func updateUI() {
        let totalBytes = downloadService.totalDiskUsage()
        let formattedSize = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        let titlesWord = pluralizeTitles(count: groups.count)
        let activeCount = groups.filter(\.isDownloading).count
        if activeCount > 0 {
            headerLabel.text = "Занято: \(formattedSize) • Загружается тайтлов: \(activeCount)"
        } else {
            headerLabel.text = "Занято: \(formattedSize) • \(groups.count) \(titlesWord)"
        }

        let isEmpty = groups.isEmpty
        emptyView.isHidden = !isEmpty
        tableView.tableHeaderView?.isHidden = isEmpty
        tableView.reloadData()
    }

    private func pluralizeTitles(count: Int) -> String {
        let remainder10 = count % 10
        let remainder100 = count % 100
        if remainder100 >= 11 && remainder100 <= 19 {
            return "тайтлов"
        }
        if remainder10 == 1 {
            return "тайтл"
        }
        if remainder10 >= 2 && remainder10 <= 4 {
            return "тайтла"
        }
        return "тайтлов"
    }

    @objc private func navigateToCatalog() {
        menuService.setMenuItem(type: .catalog)
    }

    @objc private func confirmClearAll() {
        let alert = UIAlertController(
            title: "Очистить все загрузки?",
            message: "Все скачанные тайтлы и активные загрузки будут удалены с устройства.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.Buttons.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: "Удалить все", style: .destructive) { [weak self] _ in
            guard let self else { return }
            for group in self.groups {
                self.downloadService.cancelAll(seriesID: group.seriesID)
                self.downloadService.deleteAll(seriesID: group.seriesID)
            }
        })
        present(alert, animated: true)
    }

    private func downloadEntireTitle(for group: DownloadedSeriesGroup) {
        guard !downloadingSeriesIDs.contains(group.seriesID) else { return }
        downloadingSeriesIDs.insert(group.seriesID)
        tableView.reloadData()

        mainService.series(with: group.seriesID)
            .receive(on: DispatchQueue.main)
            .flatMap { [downloadService, playerService] series in
                downloadService.downloadAll(series: series, preferredQuality: playerService.fetchSettings().quality)
                    .mapError { $0 as Error }
            }
            .sink(receiveCompletion: { [weak self] completion in
                guard let self else { return }
                self.downloadingSeriesIDs.remove(group.seriesID)
                self.tableView.reloadData()
                if case .failure(let error) = completion {
                    let alert = UIAlertController(
                        title: "Не удалось начать загрузку",
                        message: error.message,
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    self.present(alert, animated: true)
                }
            }, receiveValue: { _ in })
            .store(in: &cancellables)
    }

    private func play(group: DownloadedSeriesGroup) {
        let playlist = group.episodes.compactMap { item -> PlaylistItem? in
            guard let localURL = downloadService.localAssetURL(for: item.episodeID, seriesID: group.seriesID) else { return nil }
            return item.playlistItem(localURL: localURL)
        }

        guard let first = playlist.first else { return }
        let series = Series(
            id: group.seriesID,
            title: group.seriesTitle,
            poster: group.posterURL,
            episodesTotal: group.totalEpisodesCount,
            playlist: playlist
        )

        let playerVC = PlayerAssembly.createModule(series: series, userID: nil, episode: first)
        playerVC.modalPresentationStyle = .fullScreen
        present(playerVC, animated: true)
    }

    // MARK: - UITableViewDataSource & Delegate

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        groups.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: DownloadedTitleCell.reuseIdentifier,
            for: indexPath
        ) as? DownloadedTitleCell else {
            return UITableViewCell()
        }
        let group = groups[indexPath.row]
        let isDownloading = downloadingSeriesIDs.contains(group.seriesID)

        cell.configure(
            with: group,
            isDownloadingAll: isDownloading,
            onDownloadAll: { [weak self] in
                self?.downloadEntireTitle(for: group)
            },
            onCancelDownload: { [weak self] in
                self?.downloadService.cancelAll(seriesID: group.seriesID)
            },
            onPlay: { [weak self] in
                self?.play(group: group)
            },
            onDelete: { [weak self] in
                self?.confirmDeleteTitle(group: group)
            }
        )
        return cell
    }

    public func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        144
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let group = groups[indexPath.row]
        let detailVC = DownloadedTitleDetailViewController(
            group: group,
            downloadService: downloadService,
            mainService: mainService,
            playerService: playerService
        )
        navigationController?.pushViewController(detailVC, animated: true)
    }

    private func confirmDeleteTitle(group: DownloadedSeriesGroup) {
        let alert = UIAlertController(
            title: "Удалить тайтл?",
            message: "Все скачанные серии тайтла «\(group.seriesTitle)» будут удалены с устройства.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        alert.addAction(UIAlertAction(title: "Удалить", style: .destructive) { [weak self] _ in
            self?.downloadService.deleteAll(seriesID: group.seriesID)
        })
        present(alert, animated: true)
    }

    public func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        if editingStyle == .delete {
            let group = groups[indexPath.row]
            confirmDeleteTitle(group: group)
        }
    }
}

// MARK: - DownloadedTitleCell

final class DownloadedTitleCell: UITableViewCell {
    static let reuseIdentifier = "DownloadedTitleCell"

    private let cardView = UIView()
    private let posterImageView = UIImageView()
    private let titleLabel = UILabel()
    private let countBadge = UILabel()
    private let sizeLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let downloadAllButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let playButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private let chevronImageView = UIImageView(image: UIImage(systemName: "chevron.right"))

    private var onDownloadAll: (() -> Void)?
    private var onCancelDownload: (() -> Void)?
    private var onPlay: (() -> Void)?
    private var onDelete: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        backgroundColor = .clear
        selectionStyle = .none

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.backgroundColor = UIColor(named: "surfaces/content") ?? .secondarySystemBackground
        cardView.layer.cornerRadius = 14
        cardView.clipsToBounds = true
        contentView.addSubview(cardView)

        // Poster
        posterImageView.translatesAutoresizingMaskIntoConstraints = false
        posterImageView.contentMode = .scaleAspectFill
        posterImageView.layer.cornerRadius = 10
        posterImageView.clipsToBounds = true
        posterImageView.backgroundColor = UIColor(named: "surfaces/background") ?? .systemBackground

        // Title
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 15, weight: .bold)
        titleLabel.textColor = UIColor(named: "text/main") ?? .label
        titleLabel.numberOfLines = 2

        // Count Badge
        countBadge.translatesAutoresizingMaskIntoConstraints = false
        countBadge.font = .systemFont(ofSize: 12, weight: .semibold)
        countBadge.textColor = UIColor(named: "tint/active") ?? .systemOrange

        // Size
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        sizeLabel.textColor = UIColor(named: "text/secondary") ?? .secondaryLabel

        // Progress View
        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.progressTintColor = UIColor(named: "tint/active") ?? .systemOrange
        progressView.trackTintColor = (UIColor(named: "tint/active") ?? .systemOrange).withAlphaComponent(0.2)
        progressView.layer.cornerRadius = 2
        progressView.clipsToBounds = true
        progressView.isHidden = true

        // Download All Button
        downloadAllButton.translatesAutoresizingMaskIntoConstraints = false
        downloadAllButton.layer.cornerRadius = 8
        downloadAllButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .bold)
        downloadAllButton.imageEdgeInsets = UIEdgeInsets(top: 0, left: -4, bottom: 0, right: 4)
        downloadAllButton.addTarget(self, action: #selector(downloadAllTapped), for: .touchUpInside)

        // Cancel Button (лаконичная кнопка отмены скачивания)
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.layer.cornerRadius = 8
        cancelButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        cancelButton.setTitle("Отменить", for: .normal)
        cancelButton.setImage(UIImage(systemName: "xmark.circle"), for: .normal)
        cancelButton.tintColor = .systemRed
        cancelButton.backgroundColor = UIColor.systemRed.withAlphaComponent(0.12)
        cancelButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        cancelButton.imageEdgeInsets = UIEdgeInsets(top: 0, left: -4, bottom: 0, right: 4)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        cancelButton.isHidden = true

        // Play Button
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.setImage(UIImage(systemName: "play.circle.fill"), for: .normal)
        playButton.tintColor = UIColor(named: "tint/active") ?? .systemOrange
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)

        // Delete Button
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.setImage(UIImage(systemName: "trash"), for: .normal)
        deleteButton.tintColor = UIColor(named: "text/secondary") ?? .secondaryLabel
        deleteButton.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)

        // Chevron
        chevronImageView.translatesAutoresizingMaskIntoConstraints = false
        chevronImageView.tintColor = UIColor(named: "text/secondary") ?? .secondaryLabel
        chevronImageView.contentMode = .scaleAspectFit

        cardView.addSubview(posterImageView)
        cardView.addSubview(titleLabel)
        cardView.addSubview(countBadge)
        cardView.addSubview(sizeLabel)
        cardView.addSubview(progressView)
        cardView.addSubview(downloadAllButton)
        cardView.addSubview(cancelButton)
        cardView.addSubview(playButton)
        cardView.addSubview(deleteButton)
        cardView.addSubview(chevronImageView)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 5),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            posterImageView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 10),
            posterImageView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 10),
            posterImageView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -10),
            posterImageView.widthAnchor.constraint(equalToConstant: 75),

            chevronImageView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -12),
            chevronImageView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 14),
            chevronImageView.widthAnchor.constraint(equalToConstant: 12),
            chevronImageView.heightAnchor.constraint(equalToConstant: 16),

            titleLabel.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: posterImageView.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: chevronImageView.leadingAnchor, constant: -8),

            countBadge.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            countBadge.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            countBadge.trailingAnchor.constraint(lessThanOrEqualTo: chevronImageView.leadingAnchor, constant: -8),

            sizeLabel.topAnchor.constraint(equalTo: countBadge.bottomAnchor, constant: 2),
            sizeLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            sizeLabel.trailingAnchor.constraint(lessThanOrEqualTo: chevronImageView.leadingAnchor, constant: -8),

            progressView.topAnchor.constraint(equalTo: sizeLabel.bottomAnchor, constant: 6),
            progressView.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            progressView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -16),
            progressView.heightAnchor.constraint(equalToConstant: 3),

            downloadAllButton.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            downloadAllButton.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -10),
            downloadAllButton.heightAnchor.constraint(equalToConstant: 28),

            cancelButton.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            cancelButton.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -10),
            cancelButton.heightAnchor.constraint(equalToConstant: 28),

            playButton.leadingAnchor.constraint(equalTo: downloadAllButton.trailingAnchor, constant: 8),
            playButton.centerYAnchor.constraint(equalTo: downloadAllButton.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 28),
            playButton.heightAnchor.constraint(equalToConstant: 28),

            deleteButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -10),
            deleteButton.centerYAnchor.constraint(equalTo: downloadAllButton.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 28),
            deleteButton.heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    func configure(
        with group: DownloadedSeriesGroup,
        isDownloadingAll: Bool,
        onDownloadAll: @escaping () -> Void,
        onCancelDownload: @escaping () -> Void,
        onPlay: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.onDownloadAll = onDownloadAll
        self.onCancelDownload = onCancelDownload
        self.onPlay = onPlay
        self.onDelete = onDelete

        titleLabel.text = group.seriesTitle

        if let poster = group.posterURL {
            posterImageView.setImage(from: poster, placeholder: DefaultPlaceholder())
        }

        updateProgress(with: group, isDownloadingAll: isDownloadingAll)
    }

    func updateProgress(with group: DownloadedSeriesGroup, isDownloadingAll: Bool) {
        let sizeFormatted = ByteCountFormatter.string(fromByteCount: group.totalSize, countStyle: .file)

        if group.isDownloading {
            progressView.isHidden = false
            progressView.setProgress(Float(group.overallProgress), animated: true)

            let percent = Int(group.overallProgress * 100)
            if group.downloadingCount > 1 {
                countBadge.text = "Загрузка (\(group.downloadingCount) серий) • \(percent)%"
            } else {
                countBadge.text = "Загрузка: \(percent)%"
            }
            countBadge.textColor = UIColor(named: "tint/active") ?? .systemOrange

            if group.downloadedCount > 0 {
                sizeLabel.text = "\(sizeFormatted) • Скачано \(group.downloadedCount) серий"
                playButton.isHidden = false
                deleteButton.isHidden = false
            } else {
                sizeLabel.text = "Загрузка видео"
                playButton.isHidden = true
                deleteButton.isHidden = true
            }

            downloadAllButton.isHidden = true
            cancelButton.isHidden = false
        } else {
            progressView.isHidden = true
            cancelButton.isHidden = true
            downloadAllButton.isHidden = false
            playButton.isHidden = group.downloadedCount == 0
            deleteButton.isHidden = false

            sizeLabel.text = sizeFormatted

            if let total = group.totalEpisodesCount, total > 0 {
                if group.isAllDownloaded {
                    countBadge.text = "✓ Скачан полностью (\(group.downloadedCount) серий)"
                    countBadge.textColor = .systemGreen
                } else {
                    countBadge.text = "Скачано: \(group.downloadedCount) из \(total) серий"
                    countBadge.textColor = UIColor(named: "tint/active") ?? .systemOrange
                }
            } else {
                countBadge.text = "Скачано: \(group.downloadedCount) серий"
                countBadge.textColor = UIColor(named: "tint/active") ?? .systemOrange
            }

            let failureCount = group.episodes.filter { episode in
                if case .failed = episode.state { return true }
                return false
            }.count
            if failureCount > 0 {
                countBadge.text = "Ошибок загрузки: \(failureCount)"
                countBadge.textColor = .systemRed
            }

            // Configure "Скачать весь тайтл" button
            if group.isAllDownloaded {
                downloadAllButton.setTitle("Все серии скачаны", for: .normal)
                downloadAllButton.setImage(UIImage(systemName: "checkmark"), for: .normal)
                downloadAllButton.tintColor = .systemGreen
                downloadAllButton.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.12)
                downloadAllButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
                downloadAllButton.isEnabled = false
            } else if isDownloadingAll {
                downloadAllButton.setTitle("Загрузка...", for: .normal)
                downloadAllButton.setImage(UIImage(systemName: "arrow.triangle.2.circlepath"), for: .normal)
                downloadAllButton.tintColor = .white
                downloadAllButton.backgroundColor = (UIColor(named: "tint/active") ?? .systemOrange).withAlphaComponent(0.6)
                downloadAllButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
                downloadAllButton.isEnabled = false
            } else {
                downloadAllButton.setTitle("Скачать весь тайтл", for: .normal)
                downloadAllButton.setImage(UIImage(systemName: "arrow.down.circle.fill"), for: .normal)
                downloadAllButton.tintColor = .white
                downloadAllButton.backgroundColor = UIColor(named: "tint/active") ?? .systemOrange
                downloadAllButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
                downloadAllButton.isEnabled = true
            }
        }
    }

    @objc private func downloadAllTapped() {
        onDownloadAll?()
    }

    @objc private func cancelTapped() {
        onCancelDownload?()
    }

    @objc private func playTapped() {
        onPlay?()
    }

    @objc private func deleteTapped() {
        onDelete?()
    }
}
