//
//  SkipViewModel.swift
//  Anilibria
//
//  Created by Ivan Morozov on 19.05.2025.
//  Copyright © 2025 Иван Морозов. All rights reserved.
//

import Foundation
import Combine

final class SkipViewModel {
    private var mode: SkipCreditsMode = .disabled
    private var ranges: [Range<Int>] = []
    private var currentRange: Range<Int>?
    private var timerSubscriber: AnyCancellable?

    @Published private(set) var autoSkipTimeLeft = 0
    @Published private(set) var canSkip = false

    var isActive = false
    var skipHandler: ((Double) -> Void)?

    func set(item: PlayItem?) {
        ranges = [item?.value.openingRange, item?.value.endingRange].compactMap { $0 }
        currentRange = nil
        refresh()
    }

    func set(mode: SkipCreditsMode) {
        guard mode != self.mode else { return }
        self.mode = mode
        refresh()
    }

    func update(time: Double) {
        guard time.isFinite, time >= 0, time < Double(Int.max) else { return }
        let range = ranges.first { $0.contains(Int(time)) }
        guard range != currentRange else { return }
        currentRange = range
        refresh()
    }

    func skip() {
        guard canSkip, let end = currentRange?.upperBound else { return }
        // Use the absolute boundary, independent of slider rounding and playback rate.
        watch()
        skipHandler?(Double(end))
    }

    func watch() {
        // Suppress the prompt until playback leaves this interval.
        timerSubscriber = nil
        autoSkipTimeLeft = 0
        canSkip = false
    }

    private func refresh() {
        timerSubscriber = nil
        canSkip = mode != .disabled && currentRange != nil
        autoSkipTimeLeft = canSkip && mode == .automatic ? 5 : 0
        guard autoSkipTimeLeft > 0 else { return }
        timerSubscriber = Timer.publish(every: 1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self, isActive else { return }
                autoSkipTimeLeft -= 1
                if autoSkipTimeLeft == 0 { skip() }
            }
    }
}
