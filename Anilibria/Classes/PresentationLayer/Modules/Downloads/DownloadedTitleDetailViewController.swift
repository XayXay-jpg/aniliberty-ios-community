//
//  DownloadedTitleDetailViewController.swift
//  Anilibria
//
//  Created by Antigravity on 27.09.2026.
//

import Combine
import Kingfisher
import UIKit

final class DownloadedTitleDetailViewController: BaseViewController, UITableViewDataSource, UITableViewDelegate {
    private let seriesID: Int
    private var group: DownloadedSeriesGroup
    private let downloadService: HLSDownloadService
    private let mainService: MainService
    private let playerService: PlayerService

    private var cancellables = Set<AnyCancellable>()
    private var isDownloadingAll: Bool = false

    private let tableView = UITableView(frame: .zero, style: .grouped)
    private let headerContainer = UIView()
    private let posterImageView = UIImageView()
    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private let sizeLabel = UILabel()
    private let headerProgressView = UIProgressView(progressViewStyle: .default)
    private let downloadAllButton = UIButton(type: .system)
    private let playAllButton = UIButton(type: .system)
    private let deleteTitleButton = UIButton(type: .system)
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)

    init(
        group: DownloadedSeriesGroup,
        downloadService: HLSDownloadService = HLSDownloadServiceImp.shared,
        mainService: MainService = MainAppCoordinator.shared.container.resolve(),
        playerService: PlayerService = MainAppCoordinator.shared.container.resolve()
    ) {
        self.seriesID = group.seriesID
        self.group = group
        self.downloadService = downloadService
        self.mainService = mainService
        self.playerService = playerService
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        self.title = group.seriesTitle
        setupUI()
        bindLiveUpdates()
    }

    private func setupUI() {
        view.backgroundColor = UIColor(named: "surfaces/background") ?? .systemBackground

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(DownloadedEpisodeDetailCell.self, forCellReuseIdentifier: DownloadedEpisodeDetailCell.reuseIdentifier)
        view.addSubview(tableView)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        setupHeader()
        updateHeaderData()
    }

    private func setupHeader() {
        headerContainer.backgroundColor = .clear
        headerContainer.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: 265)

        posterImageView.translatesAutoresizingMaskIntoConstraints = false
        posterImageView.contentMode = .scaleAspectFill
        posterImageView.layer.cornerRadius = 10
        posterImageView.clipsToBounds = true
        posterImageView.backgroundColor = UIColor(named: "surfaces/content") ?? .secondarySystemBackground

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 18, weight: .bold)
        titleLabel.textColor = UIColor(named: "text/main") ?? .label
        titleLabel.numberOfLines = 2

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .systemFont(ofSize: 14, weight: .medium)
        countLabel.textColor = UIColor(named: "tint/active") ?? .systemOrange

        sizeLabel.translatesAutoresizingMaskIntoConstraints = false
        sizeLabel.font = .systemFont(ofSize: 13, weight: .regular)
        sizeLabel.textColor = UIColor(named: "text/secondary") ?? .secondaryLabel

        // Header Progress View
        headerProgressView.translatesAutoresizingMaskIntoConstraints = false
        headerProgressView.progressTintColor = UIColor(named: "tint/active") ?? .systemOrange
        headerProgressView.trackTintColor = (UIColor(named: "tint/active") ?? .systemOrange).withAlphaComponent(0.2)
        headerProgressView.layer.cornerRadius = 2
        headerProgressView.clipsToBounds = true
        headerProgressView.isHidden = true

        // Button: Скачать весь тайтл / Отменить загрузку
        downloadAllButton.translatesAutoresizingMaskIntoConstraints = false
        downloadAllButton.layer.cornerRadius = 10
        downloadAllButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .bold)
        downloadAllButton.setImage(UIImage(systemName: "arrow.down.circle.fill"), for: .normal)
        downloadAllButton.tintColor = .white
        downloadAllButton.backgroundColor = UIColor(named: "tint/active") ?? .systemOrange
        downloadAllButton.imageEdgeInsets = UIEdgeInsets(top: 0, left: -6, bottom: 0, right: 6)
        downloadAllButton.addTarget(self, action: #selector(downloadAllButtonAction), for: .touchUpInside)

        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        loadingIndicator.hidesWhenStopped = true
        loadingIndicator.color = .white

        // Button: Смотреть все
        playAllButton.translatesAutoresizingMaskIntoConstraints = false
        playAllButton.layer.cornerRadius = 10
        playAllButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        playAllButton.setTitle("Смотреть офлайн", for: .normal)
        playAllButton.setImage(UIImage(systemName: "play.fill"), for: .normal)
        playAllButton.tintColor = UIColor(named: "text/main") ?? .label
        playAllButton.backgroundColor = UIColor(named: "surfaces/content") ?? .secondarySystemBackground
        playAllButton.imageEdgeInsets = UIEdgeInsets(top: 0, left: -6, bottom: 0, right: 6)
        playAllButton.addTarget(self, action: #selector(playFirstEpisode), for: .touchUpInside)

        // Button: Удалить тайтл
        deleteTitleButton.translatesAutoresizingMaskIntoConstraints = false
        deleteTitleButton.layer.cornerRadius = 10
        deleteTitleButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        deleteTitleButton.setTitle("Удалить все серии", for: .normal)
        deleteTitleButton.setImage(UIImage(systemName: "trash"), for: .normal)
        deleteTitleButton.tintColor = .systemRed
        deleteTitleButton.imageEdgeInsets = UIEdgeInsets(top: 0, left: -4, bottom: 0, right: 4)
        deleteTitleButton.addTarget(self, action: #selector(confirmDeleteEntireTitle), for: .touchUpInside)

        headerContainer.addSubview(posterImageView)
        headerContainer.addSubview(titleLabel)
        headerContainer.addSubview(countLabel)
        headerContainer.addSubview(sizeLabel)
        headerContainer.addSubview(headerProgressView)
        headerContainer.addSubview(downloadAllButton)
        headerContainer.addSubview(loadingIndicator)
        headerContainer.addSubview(playAllButton)
        headerContainer.addSubview(deleteTitleButton)

        NSLayoutConstraint.activate([
            posterImageView.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: 16),
            posterImageView.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 16),
            posterImageView.widthAnchor.constraint(equalToConstant: 80),
            posterImageView.heightAnchor.constraint(equalToConstant: 114),

            titleLabel.topAnchor.constraint(equalTo: posterImageView.topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: posterImageView.trailingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -16),

            countLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 6),
            countLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            countLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            sizeLabel.topAnchor.constraint(equalTo: countLabel.bottomAnchor, constant: 4),
            sizeLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            sizeLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            headerProgressView.topAnchor.constraint(equalTo: posterImageView.bottomAnchor, constant: 12),
            headerProgressView.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 16),
            headerProgressView.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -16),
            headerProgressView.heightAnchor.constraint(equalToConstant: 3),

            downloadAllButton.topAnchor.constraint(equalTo: headerProgressView.bottomAnchor, constant: 10),
            downloadAllButton.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 16),
            downloadAllButton.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -16),
            downloadAllButton.heightAnchor.constraint(equalToConstant: 44),

            loadingIndicator.trailingAnchor.constraint(equalTo: downloadAllButton.trailingAnchor, constant: -16),
            loadingIndicator.centerYAnchor.constraint(equalTo: downloadAllButton.centerYAnchor),

            playAllButton.topAnchor.constraint(equalTo: downloadAllButton.bottomAnchor, constant: 8),
            playAllButton.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 16),
            playAllButton.trailingAnchor.constraint(equalTo: headerContainer.centerXAnchor, constant: -4),
            playAllButton.heightAnchor.constraint(equalToConstant: 38),

            deleteTitleButton.topAnchor.constraint(equalTo: downloadAllButton.bottomAnchor, constant: 8),
            deleteTitleButton.leadingAnchor.constraint(equalTo: headerContainer.centerXAnchor, constant: 4),
            deleteTitleButton.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -16),
            deleteTitleButton.heightAnchor.constraint(equalToConstant: 38),
        ])

        tableView.tableHeaderView = headerContainer
    }

    private func updateHeaderData() {
        titleLabel.text = group.seriesTitle
        let sizeFormatted = ByteCountFormatter.string(fromByteCount: group.totalSize, countStyle: .file)
        sizeLabel.text = "Занято места: \(sizeFormatted)"

        if let poster = group.posterURL {
            posterImageView.setImage(from: poster, placeholder: DefaultPlaceholder())
        }

        if group.isDownloading {
            headerProgressView.isHidden = false
            headerProgressView.setProgress(Float(group.overallProgress), animated: true)

            let percent = Int(group.overallProgress * 100)
            if let total = group.totalEpisodesCount, total > 0 {
                countLabel.text = "Загрузка: \(percent)% • Скачано \(group.downloadedCount) из \(total)"
            } else {
                countLabel.text = "Загрузка: \(percent)% • Скачано серий: \(group.downloadedCount)"
            }
            countLabel.textColor = UIColor(named: "tint/active") ?? .systemOrange

            downloadAllButton.setTitle("Отменить загрузку (\(percent)%)", for: .normal)
            downloadAllButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
            downloadAllButton.tintColor = .systemRed
            downloadAllButton.backgroundColor = UIColor.systemRed.withAlphaComponent(0.15)
            downloadAllButton.isEnabled = true
        } else {
            headerProgressView.isHidden = true

            if let total = group.totalEpisodesCount, total > 0 {
                if group.isAllDownloaded {
                    countLabel.text = "✓ Все \(group.downloadedCount) серий скачаны"
                    countLabel.textColor = .systemGreen
                } else {
                    countLabel.text = "Скачано: \(group.downloadedCount) из \(total) серий"
                    countLabel.textColor = UIColor(named: "tint/active") ?? .systemOrange
                }
            } else {
                countLabel.text = "Скачано: \(group.downloadedCount) серий"
                countLabel.textColor = UIColor(named: "tint/active") ?? .systemOrange
            }

            if group.isAllDownloaded {
                downloadAllButton.setTitle("Все серии уже скачаны", for: .normal)
                downloadAllButton.setImage(UIImage(systemName: "checkmark.circle.fill"), for: .normal)
                downloadAllButton.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.85)
                downloadAllButton.tintColor = .white
                downloadAllButton.isEnabled = false
            } else {
                let titleText: String
                if let total = group.totalEpisodesCount, total > group.downloadedCount {
                    titleText = "Скачать оставшиеся \(total - group.downloadedCount) серий"
                } else {
                    titleText = "Скачать весь тайтл разом"
                }
                downloadAllButton.setTitle(titleText, for: .normal)
                downloadAllButton.setImage(UIImage(systemName: "arrow.down.circle.fill"), for: .normal)
                downloadAllButton.backgroundColor = UIColor(named: "tint/active") ?? .systemOrange
                downloadAllButton.tintColor = .white
                downloadAllButton.isEnabled = !isDownloadingAll
            }
        }

        playAllButton.isEnabled = group.downloadedCount > 0
        playAllButton.alpha = group.downloadedCount > 0 ? 1.0 : 0.4
    }

    private func bindLiveUpdates() {
        downloadService.observeGroupedDownloads()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] groups in
                guard let self else { return }
                if let updated = groups.first(where: { $0.seriesID == self.seriesID }) {
                    self.group = updated
                    self.updateHeaderData()
                    self.tableView.reloadData()
                } else {
                    // All episodes for this series were deleted or cancelled
                    self.navigationController?.popViewController(animated: true)
                }
            }
            .store(in: &cancellables)
    }

    private func updateVisibleCells() {
        for cell in tableView.visibleCells {
            if let episodeCell = cell as? DownloadedEpisodeDetailCell,
               let indexPath = tableView.indexPath(for: episodeCell),
               indexPath.row < group.episodes.count {
                let episode = group.episodes[indexPath.row]
                episodeCell.updateProgress(with: episode)
            }
        }
    }

    // MARK: - Actions

    @objc private func downloadAllButtonAction() {
        if group.isDownloading {
            downloadService.cancelAll(seriesID: seriesID)
            return
        }
        downloadAllTapped()
    }

    private func downloadAllTapped() {
        guard !isDownloadingAll else { return }
        isDownloadingAll = true
        downloadAllButton.isEnabled = false
        loadingIndicator.startAnimating()

        mainService.series(with: seriesID)
            .receive(on: DispatchQueue.main)
            .flatMap { [downloadService, playerService] series in
                downloadService.downloadAll(series: series, preferredQuality: playerService.fetchSettings().quality)
                    .mapError { $0 as Error }
            }
            .sink(receiveCompletion: { [weak self] completion in
                guard let self else { return }
                self.isDownloadingAll = false
                self.loadingIndicator.stopAnimating()
                self.downloadAllButton.isEnabled = true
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

    @objc private func playFirstEpisode() {
        guard let first = group.episodes.first(where: { $0.isDownloaded }) ?? group.episodes.first else { return }
        play(episode: first)
    }

    private func play(episode: OfflineEpisodeItem) {
        let playlist = group.episodes.compactMap { item -> PlaylistItem? in
            guard let localURL = downloadService.localAssetURL(for: item.episodeID, seriesID: group.seriesID) else { return nil }
            return item.playlistItem(localURL: localURL)
        }

        guard !playlist.isEmpty else { return }
        let targetEpisode = playlist.first(where: { $0.id == episode.episodeID }) ?? playlist.first!
        let series = Series(
            id: group.seriesID,
            title: group.seriesTitle,
            poster: group.posterURL,
            episodesTotal: group.totalEpisodesCount,
            playlist: playlist
        )

        let playerVC = PlayerAssembly.createModule(series: series, userID: nil, episode: targetEpisode)
        playerVC.modalPresentationStyle = .fullScreen
        present(playerVC, animated: true)
    }

    @objc private func confirmDeleteEntireTitle() {
        let alert = UIAlertController(
            title: "Удалить тайтл?",
            message: "Все скачанные серии тайтла «\(group.seriesTitle)» будут удалены с устройства.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        alert.addAction(UIAlertAction(title: "Удалить все", style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.downloadService.deleteAll(seriesID: self.seriesID)
        })
        present(alert, animated: true)
    }

    // MARK: - UITableViewDataSource & Delegate

    public func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        group.episodes.count
    }

    public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(
            withIdentifier: DownloadedEpisodeDetailCell.reuseIdentifier,
            for: indexPath
        ) as? DownloadedEpisodeDetailCell else {
            return UITableViewCell()
        }
        let episode = group.episodes[indexPath.row]
        cell.configure(
            with: episode,
            onCancel: { [weak self] in
                guard let self else { return }
                self.downloadService.cancel(seriesID: self.seriesID, episodeID: episode.episodeID)
            },
            onDelete: { [weak self] in
                guard let self else { return }
                self.downloadService.delete(seriesID: self.seriesID, episodeID: episode.episodeID)
            }
        )
        return cell
    }

    public func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        78
    }

    public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let episode = group.episodes[indexPath.row]
        if episode.isDownloaded {
            play(episode: episode)
        }
    }

    public func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        if editingStyle == .delete {
            let episode = group.episodes[indexPath.row]
            if episode.isDownloading {
                downloadService.cancel(seriesID: seriesID, episodeID: episode.episodeID)
            } else {
                downloadService.delete(seriesID: seriesID, episodeID: episode.episodeID)
            }
        }
    }
}

// MARK: - DownloadedEpisodeDetailCell

final class DownloadedEpisodeDetailCell: UITableViewCell {
    static let reuseIdentifier = "DownloadedEpisodeDetailCell"

    private let cardView = UIView()
    private let numberBadge = UILabel()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let playIcon = UIImageView(image: UIImage(systemName: "play.circle.fill"))
    private let cancelButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)

    private var onCancel: (() -> Void)?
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
        cardView.layer.cornerRadius = 10
        cardView.clipsToBounds = true
        contentView.addSubview(cardView)

        numberBadge.translatesAutoresizingMaskIntoConstraints = false
        numberBadge.font = .systemFont(ofSize: 13, weight: .bold)
        numberBadge.textColor = UIColor(named: "tint/active") ?? .systemOrange
        numberBadge.textAlignment = .center
        numberBadge.backgroundColor = (UIColor(named: "tint/active") ?? .systemOrange).withAlphaComponent(0.12)
        numberBadge.layer.cornerRadius = 16
        numberBadge.clipsToBounds = true

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = UIColor(named: "text/main") ?? .label

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        subtitleLabel.textColor = UIColor(named: "text/secondary") ?? .secondaryLabel

        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.progressTintColor = UIColor(named: "tint/active") ?? .systemOrange
        progressView.trackTintColor = (UIColor(named: "tint/active") ?? .systemOrange).withAlphaComponent(0.2)
        progressView.layer.cornerRadius = 1.5
        progressView.clipsToBounds = true
        progressView.isHidden = true

        playIcon.translatesAutoresizingMaskIntoConstraints = false
        playIcon.tintColor = UIColor(named: "tint/active") ?? .systemOrange
        playIcon.contentMode = .scaleAspectFit

        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.setImage(UIImage(systemName: "xmark.circle"), for: .normal)
        cancelButton.tintColor = .systemRed
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        cancelButton.isHidden = true

        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.setImage(UIImage(systemName: "trash"), for: .normal)
        deleteButton.tintColor = UIColor(named: "text/secondary") ?? .secondaryLabel
        deleteButton.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)

        cardView.addSubview(numberBadge)
        cardView.addSubview(titleLabel)
        cardView.addSubview(subtitleLabel)
        cardView.addSubview(progressView)
        cardView.addSubview(playIcon)
        cardView.addSubview(cancelButton)
        cardView.addSubview(deleteButton)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 4),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),

            numberBadge.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 12),
            numberBadge.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            numberBadge.widthAnchor.constraint(equalToConstant: 32),
            numberBadge.heightAnchor.constraint(equalToConstant: 32),

            titleLabel.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: numberBadge.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: deleteButton.leadingAnchor, constant: -8),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: deleteButton.leadingAnchor, constant: -8),

            progressView.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 5),
            progressView.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            progressView.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -8),
            progressView.heightAnchor.constraint(equalToConstant: 3),

            cancelButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -8),
            cancelButton.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            cancelButton.widthAnchor.constraint(equalToConstant: 34),
            cancelButton.heightAnchor.constraint(equalToConstant: 34),

            deleteButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -8),
            deleteButton.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 34),
            deleteButton.heightAnchor.constraint(equalToConstant: 34),

            playIcon.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -4),
            playIcon.centerYAnchor.constraint(equalTo: cardView.centerYAnchor),
            playIcon.widthAnchor.constraint(equalToConstant: 24),
            playIcon.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    func configure(
        with episode: OfflineEpisodeItem,
        onCancel: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.onCancel = onCancel
        self.onDelete = onDelete

        if let ord = episode.ordinal {
            numberBadge.text = "\(Int(ord))"
        } else {
            numberBadge.text = "•"
        }
        titleLabel.text = episode.episodeTitle

        updateProgress(with: episode)
    }

    func updateProgress(with episode: OfflineEpisodeItem) {
        if episode.isDownloading {
            playIcon.isHidden = true
            deleteButton.isHidden = true
            cancelButton.isHidden = false
            progressView.isHidden = false
            progressView.setProgress(Float(episode.progress), animated: true)

            if episode.state == .queued {
                subtitleLabel.text = "В очереди на загрузку • \(episode.quality)"
            } else {
                let percent = Int(episode.progress * 100)
                subtitleLabel.text = "Загрузка: \(percent)% • \(episode.quality)"
            }
            subtitleLabel.textColor = UIColor(named: "tint/active") ?? .systemOrange
        } else if episode.isDownloaded {
            cancelButton.isHidden = true
            progressView.isHidden = true
            playIcon.isHidden = false
            deleteButton.isHidden = false

            let size = ByteCountFormatter.string(fromByteCount: episode.sizeBytes, countStyle: .file)
            subtitleLabel.text = "\(episode.quality) • \(size)"
            subtitleLabel.textColor = UIColor(named: "text/secondary") ?? .secondaryLabel
        } else {
            cancelButton.isHidden = true
            deleteButton.isHidden = false
            playIcon.isHidden = true
            progressView.isHidden = true

            if case .failed(let message) = episode.state {
                subtitleLabel.text = "Ошибка: \(message)"
            } else {
                subtitleLabel.text = "Отменено"
            }
            subtitleLabel.textColor = .systemRed
        }
    }

    @objc private func cancelTapped() {
        onCancel?()
    }

    @objc private func deleteTapped() {
        onDelete?()
    }
}
