//
//  EpisodeCell.swift
//  Anilibria
//
//  Created by Ivan Morozov on 27.11.2025.
//  Copyright © 2025 Иван Морозов. All rights reserved.
//

import UIKit
import Combine

final class EpisodeCell: RippleViewCell {
    @IBOutlet var imageView: UIImageView!
    @IBOutlet var titleLabel: UILabel!
    @IBOutlet var subtitleLabel: UILabel!
    @IBOutlet var timeLabel: UILabel!
    @IBOutlet var effectView: UIVisualEffectView!
    @IBOutlet var progressView: UIProgressView!
    @IBOutlet var watchedButton: UIButton!

    private let timeFormatter = FormatterFactory.time.create()
    private var cancellabe: AnyCancellable?
    private var downloadCancellable: AnyCancellable?

    private let downloadButton = UIButton(type: .system)
    private let downloadIndicator = UIActivityIndicatorView(style: .medium)

    override func awakeFromNib() {
        super.awakeFromNib()
        timeLabel.superview?.smoothCorners(with: 6)
        progressView.transform = .init(scaleX: 1, y: 2)
        setupDownloadButton()
    }

    private func setupDownloadButton() {
        downloadButton.translatesAutoresizingMaskIntoConstraints = false
        downloadIndicator.translatesAutoresizingMaskIntoConstraints = false
        downloadIndicator.hidesWhenStopped = true

        if let container = watchedButton.superview?.superview {
            container.addSubview(downloadButton)
            downloadButton.addSubview(downloadIndicator)

            NSLayoutConstraint.activate([
                downloadButton.topAnchor.constraint(equalTo: container.topAnchor, constant: 2),
                downloadButton.trailingAnchor.constraint(equalTo: watchedButton.superview!.leadingAnchor, constant: 4),
                downloadButton.widthAnchor.constraint(equalToConstant: 36),
                downloadButton.heightAnchor.constraint(equalToConstant: 36),

                downloadIndicator.centerXAnchor.constraint(equalTo: downloadButton.centerXAnchor),
                downloadIndicator.centerYAnchor.constraint(equalTo: downloadButton.centerYAnchor)
            ])
        }
    }

    func configure(_ episode: EpisodeViewModel) {
        self.titleLabel.text = episode.item.episode
        self.subtitleLabel.text = episode.item.title
        self.timeLabel.text = timeFormatter.string(from: episode.item.duration)

        cancellabe = watchedButton.publisher(for: .touchUpInside).sink {
            episode.didTapOnWatched(episode)
        }

        downloadCancellable = downloadButton.publisher(for: .touchUpInside).sink {
            episode.didTapOnDownload?(episode)
        }

        configureDownloadState(episode.downloadState)

        if episode.timecode.isWatched {
            progressView.progress = 1
            effectView.isHidden = true
            watchedButton.setImage(.System.checkmarkAppFill, for: .normal)
        } else {
            progressView.progress = Float(episode.timecode.time) / Float(episode.item.duration)
            effectView.isHidden = false
            watchedButton.setImage(.System.app, for: .normal)
        }

        progressView.isHidden = progressView.progress == 0

        self.imageView.setImage(
            from: episode.item.preview,
            placeholder: DefaultPlaceholder()
        )

        if episode.item.preview == nil {
            effectView.isHidden = true
        }
    }

    private func configureDownloadState(_ state: HLSDownloadState) {
        switch state {
        case .notDownloaded:
            downloadIndicator.stopAnimating()
            downloadButton.setImage(UIImage(systemName: "arrow.down.circle"), for: .normal)
            downloadButton.tintColor = UIColor(named: "text/monoLight")?.withAlphaComponent(0.85) ?? .white
        case .queued, .downloading:
            downloadButton.setImage(nil, for: .normal)
            downloadIndicator.color = UIColor(named: "tint/active") ?? .systemOrange
            downloadIndicator.startAnimating()
        case .completed:
            downloadIndicator.stopAnimating()
            downloadButton.setImage(UIImage(systemName: "arrow.down.circle.fill"), for: .normal)
            downloadButton.tintColor = UIColor(named: "tint/active") ?? .systemOrange
        case .failed:
            downloadIndicator.stopAnimating()
            downloadButton.setImage(UIImage(systemName: "exclamationmark.circle"), for: .normal)
            downloadButton.tintColor = .systemRed
        }
    }

    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        self.layer.zPosition = CGFloat.createFromParts(
            int: layoutAttributes.indexPath.section,
            fractional: layoutAttributes.indexPath.row
        )
    }
}
