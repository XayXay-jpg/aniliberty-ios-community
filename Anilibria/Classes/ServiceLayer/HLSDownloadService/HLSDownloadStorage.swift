import Foundation

public final class HLSDownloadStorage {
    private let fileManager = FileManager.default
    private let queue = DispatchQueue(label: "top.anilibria.hls.storage.queue", qos: .utility)
    private let lock = NSLock()
    private var unreadableIndex = false
    private var cachedItems: [String: OfflineEpisodeItem] = [:]
    public let baseDirectory: URL
    private let homeDirectory: URL
    private var indexFileURL: URL { baseDirectory.appendingPathComponent("offline_index.json") }

    public convenience init(loadAsynchronously: Bool = false) {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Library/Application Support", isDirectory: true)
        self.init(baseDirectory: support.appendingPathComponent("OfflineEpisodes", isDirectory: true), homeDirectory: home, loadAsynchronously: loadAsynchronously)
    }

    /// Injectable roots also allow storage and index migration tests without touching user downloads.
    init(baseDirectory: URL, homeDirectory: URL, loadAsynchronously: Bool = false) {
        self.baseDirectory = baseDirectory.standardizedFileURL
        self.homeDirectory = homeDirectory.standardizedFileURL
        if loadAsynchronously { queue.async { self.loadIndex() } }
        else { queue.sync { loadIndex() } }
    }

    func whenReady(_ completion: @escaping () -> Void) { queue.async(execute: completion) }

    func performFileOperation(_ operation: @escaping () -> Void) { queue.async(execute: operation) }

    private func snapshot() -> [String: OfflineEpisodeItem] {
        lock.lock()
        defer { lock.unlock() }
        return cachedItems
    }
    private func loadIndex() {
        do {
            try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var directory = baseDirectory
            try directory.setResourceValues(values)
            guard fileManager.fileExists(atPath: indexFileURL.path) else { return }
            let data = try Data(contentsOf: indexFileURL)
            let items = try JSONDecoder().decode([String: OfflineEpisodeItem].self, from: data)
            var migratedItems: [String: OfflineEpisodeItem] = [:]
            for (_, var item) in items {
                if item.isDownloaded, let url = assetURL(for: item), fileManager.fileExists(atPath: url.path) {
                    item.state = .completed
                } else {
                    item.state = .failed(message: "Файл серии отсутствует. Скачайте её повторно.")
                }
                migratedItems[item.storageKey] = item
            }
            lock.lock()
            cachedItems = migratedItems
            lock.unlock()
        } catch {
            // Preserve an unreadable index on disk for recovery instead of overwriting it at startup.
            unreadableIndex = fileManager.fileExists(atPath: indexFileURL.path)
            PlaybackDiagnostics.record("offline index load failed code=\((error as NSError).code)")
        }
    }

    public static func itemKey(seriesID: Int, episodeID: String) -> String {
        "\(seriesID)_\(episodeID)"
    }

    public func relativePath(seriesID: Int, episodeID: String) -> String {
        "series_\(seriesID)_episode_\(sanitize(id: episodeID)).movpkg"
    }

    public func sanitize(id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return String(id.unicodeScalars.filter { allowed.contains($0) })
    }
    public func relativePath(for episodeID: String) -> String { "episode_\(sanitize(id: episodeID)).movpkg" }

    func systemRelativePath(for url: URL) throws -> String {
        guard url.isFileURL, url.pathExtension == "movpkg" else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        // AVFoundation can return a URL relative to file:///.nofollow/<container>/.
        // Normalize the system prefix before checking the canonical sandbox path.
        let path = url.path
        let normalized = path.hasPrefix("/.nofollow/")
            ? URL(fileURLWithPath: String(path.dropFirst("/.nofollow".count)))
            : url
        let root = homeDirectory.resolvingSymlinksInPath().path + "/"
        let resolved = normalized.resolvingSymlinksInPath().path
        guard resolved.hasPrefix(root + "Library/"), resolved.hasSuffix(".movpkg") else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return String(resolved.dropFirst(root.count))
    }
    func systemPackageInfo(at location: URL) throws -> (relativePath: String, sizeBytes: Int64) {
        let path = try systemRelativePath(for: location)
        let url = homeDirectory.appendingPathComponent(path)
        let size = calculateSizeOnDisk(for: url)
        guard size > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return (path, size)
    }

    func assetURL(for item: OfflineEpisodeItem) -> URL? {
        let root = item.assetLocation == .systemHome ? homeDirectory : baseDirectory
        guard !item.relativePath.isEmpty, !item.relativePath.hasPrefix("/"),
              !item.relativePath.split(separator: "/").contains("..") else { return nil }
        let url = root.appendingPathComponent(item.relativePath).standardizedFileURL
        if item.assetLocation == .systemHome {
            guard (try? systemRelativePath(for: url)) == item.relativePath else { return nil }
        } else {
            let canonicalRoot = root.resolvingSymlinksInPath().path + "/"
            guard url.resolvingSymlinksInPath().path.hasPrefix(canonicalRoot), url.pathExtension == "movpkg" else { return nil }
        }
        return url
    }
    public func localAssetURL(for episodeID: String) -> URL? {
        guard let item = getItem(for: episodeID), item.isDownloaded,
              let url = assetURL(for: item), fileManager.fileExists(atPath: url.path) else { return nil }
        return url
    }
    public func getAllItems() -> [OfflineEpisodeItem] {
        snapshot().values.sorted { $0.downloadedAt > $1.downloadedAt }
    }
    public func getItem(for episodeID: String) -> OfflineEpisodeItem? {
        let items = snapshot()
        return items[episodeID] ?? items.values.first { $0.episodeID == episodeID }
    }
    public func getItem(for seriesID: Int, episodeID: String) -> OfflineEpisodeItem? {
        let items = snapshot()
        return items[Self.itemKey(seriesID: seriesID, episodeID: episodeID)]
            ?? items[episodeID].flatMap { $0.seriesID == seriesID ? $0 : nil }
    }
    public func localAssetURL(seriesID: Int, episodeID: String) -> URL? {
        guard let item = getItem(for: seriesID, episodeID: episodeID), item.isDownloaded,
              let url = assetURL(for: item), fileManager.fileExists(atPath: url.path) else { return nil }
        return url
    }
    public func hasItem(for seriesID: Int, episodeID: String) -> Bool {
        localAssetURL(seriesID: seriesID, episodeID: episodeID) != nil
    }

    private func preserveUnreadableIndexIfNeeded() throws {
        guard unreadableIndex else { return }
        let backup = indexFileURL.appendingPathExtension("recovery-" + UUID().uuidString)
        try fileManager.copyItem(at: indexFileURL, to: backup)
        unreadableIndex = false
    }

    // Merge on the storage queue so a late API response cannot undo a deletion or a new download.
    func restoreMissingTimings(from series: Series, completion: @escaping () -> Void) {
        queue.async {
            var items = self.snapshot()
            var changed = false
            for episode in series.playlist {
                let key = Self.itemKey(seriesID: series.id, episodeID: episode.id)
                guard var item = items[key], item.isDownloaded, item.timing == nil else { continue }
                item.timing = EpisodeTiming(episode)
                items[key] = item
                changed = true
            }
            guard changed else { return }
            do {
                try self.commit(items)
                DispatchQueue.main.async(execute: completion)
            } catch {
                PlaybackDiagnostics.record("offline timing update failed")
            }
        }
    }

    private func commit(_ items: [String: OfflineEpisodeItem]) throws {
        try preserveUnreadableIndexIfNeeded()
        try JSONEncoder().encode(items).write(to: indexFileURL, options: .atomic)
        lock.lock()
        cachedItems = items
        lock.unlock()
    }

    public func save(item: OfflineEpisodeItem, completion: @escaping (Error?) -> Void = { _ in }) {
        queue.async {
            do {
                var items = self.snapshot()
                let previous = items[item.storageKey] ?? items[item.episodeID].flatMap { $0.seriesID == item.seriesID ? $0 : nil }
                if items[item.episodeID]?.seriesID == item.seriesID { items.removeValue(forKey: item.episodeID) }
                items[item.storageKey] = item
                try self.commit(items)
                if let previous, let oldURL = self.assetURL(for: previous), let newURL = self.assetURL(for: item),
                   oldURL != newURL, item.isDownloaded {
                    // Replace only after the new index is safely committed; keep failed legacy media until then.
                    try? self.fileManager.removeItem(at: oldURL)
                }
                DispatchQueue.main.async { completion(nil) }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
    }
    func discardSystemAsset(at url: URL, completion: @escaping () -> Void) {
        queue.async {
            if let path = try? self.systemRelativePath(for: url),
               !self.snapshot().values.contains(where: { $0.assetLocation == .systemHome && $0.relativePath == path }) {
                try? self.fileManager.removeItem(at: self.homeDirectory.appendingPathComponent(path))
            }
            DispatchQueue.main.async(execute: completion)
        }
    }

    public func remove(episodeID: String, seriesID: Int? = nil, expectedRelativePath: String? = nil, completion: @escaping (Error?) -> Void = { _ in }) {
        queue.async {
            do {
                var items = self.snapshot()
                let item = seriesID.map { self.getItem(for: $0, episodeID: episodeID) } ?? self.getItem(for: episodeID)
                if let expectedRelativePath, item?.relativePath != expectedRelativePath {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                if let item, let url = self.assetURL(for: item), self.fileManager.fileExists(atPath: url.path) {
                    try self.fileManager.removeItem(at: url)
                }
                if let item {
                    items.removeValue(forKey: item.storageKey)
                    if items[episodeID]?.seriesID == item.seriesID { items.removeValue(forKey: episodeID) }
                }
                try self.commit(items)
                DispatchQueue.main.async { completion(nil) }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
    }
    public func remove(seriesID: Int, episodeID: String) {
        remove(episodeID: episodeID, seriesID: seriesID)
    }
    public func totalDiskUsage() -> Int64 { snapshot().values.filter(\.isDownloaded).reduce(0) { $0 + max($1.sizeBytes, 0) } }
    public func calculateSizeOnDisk(for url: URL) -> Int64 {
        guard let enumerator = fileManager.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return enumerator.compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } }
            .reduce(0) { $0 + Int64($1) }
    }
    public func hasEnoughFreeSpace(requiredBytes: Int64 = 1_000_000_000) -> Bool {
        guard let capacity = try? baseDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage else { return true }
        return capacity > requiredBytes
    }
}
