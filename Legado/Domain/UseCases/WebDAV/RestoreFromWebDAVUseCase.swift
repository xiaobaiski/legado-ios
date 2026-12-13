import Foundation

/// 从 WebDAV 云端还原数据用例（支持选择性还原、多设备阅读进度对齐与防幽灵书保护）
public final class RestoreFromWebDAVUseCase: @unchecked Sendable {
    let bookRepository: BookRepository
    let bookmarkRepository: BookmarkRepository?
    let bookCacheRepository: BookCacheRepository?
    let bookGroupRepository: BookGroupRepository?
    let webDAVClient: WebDAVClient
    let replaceRuleStore: ReplaceRuleStore
    let txtTocRuleStore: TxtTocRuleStore
    let readRecordStore: ReadRecordStore
    let readerConfigImporter: @Sendable (String) -> Void
    private let syncCoordinator: WebDAVSyncCoordinator

    public init(
        bookRepository: BookRepository,
        bookmarkRepository: BookmarkRepository? = nil,
        bookCacheRepository: BookCacheRepository? = nil,
        bookGroupRepository: BookGroupRepository? = nil,
        webDAVClient: WebDAVClient = .shared,
        replaceRuleStore: ReplaceRuleStore = .shared,
        txtTocRuleStore: TxtTocRuleStore = .shared,
        readRecordStore: ReadRecordStore = .shared,
        readerConfigImporter: @escaping @Sendable (String) -> Void = { _ = ReaderConfigStore.importJSON($0) },
        syncCoordinator: WebDAVSyncCoordinator = .shared) {
        self.bookRepository = bookRepository
        self.bookmarkRepository = bookmarkRepository
        self.bookCacheRepository = bookCacheRepository
        self.bookGroupRepository = bookGroupRepository
        self.webDAVClient = webDAVClient
        self.replaceRuleStore = replaceRuleStore
        self.txtTocRuleStore = txtTocRuleStore
        self.readRecordStore = readRecordStore
        self.readerConfigImporter = readerConfigImporter
        self.syncCoordinator = syncCoordinator
    }

    /// 执行云端还原（默认按配置选项还原）
    public func execute(config: WebDAVConfig) async throws -> WebDAVBackupSummary {
        try await execute(config: config, options: config.syncOptions)
    }

    /// 按指定同步选项从云端还原
    public func execute(
        config: WebDAVConfig,
        options: WebDAVSyncOptions) async throws -> WebDAVBackupSummary {
        guard options.hasAnySelection else {
            throw WebDAVError.serverError(statusCode: 400, message: "请至少选择一项需要恢复的内容")
        }

        return try await syncCoordinator.withExclusiveAccess(for: config) {
            try await executeSerialized(config: config, options: options)
        }
    }

    /// 从备份 JSON 二进制数据恢复至本地存储（便捷测试与本地还原入口）
    public func restore(
        from bundleData: Data,
        options: WebDAVSyncOptions = .defaultSelection) async throws -> WebDAVBackupSummary {
        let bundle = try decodeBundle(from: bundleData)
        let payload = DownloadedRestorePayload(
            archives: [],
            remoteProgressItems: [],
            totalBytes: bundleData.count,
            initialSkippedCount: 0)
        let summary = try await applyRestore(
            bundle: bundle,
            payload: payload,
            options: options)
        return summary
    }
}

// MARK: - Private Restore Pipeline

private extension RestoreFromWebDAVUseCase {
    func executeSerialized(
        config: WebDAVConfig,
        options: WebDAVSyncOptions) async throws -> WebDAVBackupSummary {
        let data = try await webDAVClient.download(filename: "legado_backup.json", config: config)
        var bundle = try decodeBundle(from: data)
        var effectiveRulesUpdatedAt = bundle.backupTime
        if options.syncRules,
           let syncedRules = try await fetchRemoteRulesBundle(config: config),
           syncedRules.updatedAt > bundle.backupTime {
            bundle = mergeNewerRulesBundle(syncedRules, into: bundle)
            effectiveRulesUpdatedAt = syncedRules.updatedAt
        }

        let downloadedArchives = options.syncBookFiles
            ? try await downloadBookArchives(entries: bundle.bookFiles, config: config)
            : DownloadedArchivesBatch(archives: [], bytes: 0, failedCount: 0)
        let remoteProgressItems = options.syncProgress
            ? try await fetchRemoteProgressItems(config: config)
            : []

        let payload = DownloadedRestorePayload(
            archives: downloadedArchives.archives,
            remoteProgressItems: remoteProgressItems,
            totalBytes: data.count + downloadedArchives.bytes,
            initialSkippedCount: downloadedArchives.failedCount)
        let summary = try await applyRestore(
            bundle: bundle,
            payload: payload,
            options: options)
        await syncCoordinator.notifyDidRestore(
            for: config,
            options: options,
            rulesUpdatedAt: options.syncRules ? effectiveRulesUpdatedAt : nil)
        return summary
    }

    func downloadBookArchives(
        entries: [WebDAVBookFileEntry]?,
        config: WebDAVConfig) async throws -> DownloadedArchivesBatch {
        guard let entries, !entries.isEmpty else {
            return DownloadedArchivesBatch(archives: [], bytes: 0, failedCount: 0)
        }
        var archives: [WebDAVLocalBookArchive] = []
        var totalBytes = 0
        var failedCount = 0

        for entry in entries {
            try Task.checkCancellation()
            guard WebDAVSyncHelper.isSafeSingleFileName(entry.archiveFileName) else {
                failedCount += 1
                continue
            }
            do {
                let archiveData = try await webDAVClient.download(
                    subdirectories: ["books"],
                    filename: entry.archiveFileName,
                    config: config)
                totalBytes += archiveData.count
                archives.append(try WebDAVLocalBookArchive.decompress(from: archiveData))
            } catch {
                if WebDAVClient.isCancellationError(error) || Task.isCancelled {
                    throw CancellationError()
                }
                failedCount += 1
            }
        }
        return DownloadedArchivesBatch(archives: archives, bytes: totalBytes, failedCount: failedCount)
    }

    func decodeBundle(from data: Data) throws -> WebDAVBackupBundle {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(WebDAVBackupBundle.self, from: data)
    }

    func fetchRemoteRulesBundle(config: WebDAVConfig) async throws -> WebDAVRulesBundle? {
        let data: Data
        do {
            data = try await webDAVClient.download(filename: "rules_sync.json", config: config)
        } catch {
            if WebDAVClient.isCancellationError(error) || Task.isCancelled {
                throw CancellationError()
            }
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WebDAVRulesBundle.self, from: data)
    }

    func mergeNewerRulesBundle(_ synced: WebDAVRulesBundle, into bundle: WebDAVBackupBundle) -> WebDAVBackupBundle {
        WebDAVBackupBundle(
            version: bundle.version,
            backupTime: bundle.backupTime,
            appVersion: bundle.appVersion,
            books: bundle.books,
            replaceRules: synced.replaceRules.isEmpty ? bundle.replaceRules : synced.replaceRules,
            txtTocRules: synced.txtTocRules.isEmpty ? bundle.txtTocRules : synced.txtTocRules,
            readRecords: bundle.readRecords,
            readerConfigJson: synced.readerConfigJson ?? bundle.readerConfigJson,
            bookmarks: bundle.bookmarks,
            bookFiles: bundle.bookFiles,
            bookGroups: bundle.bookGroups)
    }

    func fetchRemoteProgressItems(config: WebDAVConfig) async throws -> [WebDAVBookProgress] {
        let progressData: Data
        do {
            progressData = try await webDAVClient.download(filename: "reading_progress.json", config: config)
        } catch {
            if WebDAVClient.isCancellationError(error) || Task.isCancelled {
                throw CancellationError()
            }
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(WebDAVProgressBundle.self, from: progressData))?.items ?? []
    }

    func applyRestore(
        bundle: WebDAVBackupBundle,
        payload: DownloadedRestorePayload,
        options: WebDAVSyncOptions) async throws -> WebDAVBackupSummary {
        var localBooks = try await bookRepository.getBookshelf()
        var dirtyBookUrls = Set<String>()
        var restoredBookFileCount = 0
        var handledArchiveUrls = Set<String>()

        if options.syncBookFiles {
            for archive in payload.archives {
                let targetUrl = try await restoreBookArchive(
                    archive,
                    localBooks: &localBooks,
                    dirtyBookUrls: &dirtyBookUrls,
                    applyProgress: options.syncProgress)
                handledArchiveUrls.insert(targetUrl)
                restoredBookFileCount += 1
            }
        }

        var progressResult = ProgressRestoreResult(
            books: 0,
            bookmarks: 0,
            skipped: payload.initialSkippedCount)
        if options.syncProgress {
            progressResult = try await restoreProgressAndMetadata(
                bundle: bundle,
                remoteProgressItems: payload.remoteProgressItems,
                localBooks: &localBooks,
                dirtyBookUrls: &dirtyBookUrls,
                handledArchiveUrls: handledArchiveUrls)
        }

        let booksToSave = localBooks.filter { dirtyBookUrls.contains($0.bookUrl) }
        if !booksToSave.isEmpty {
            try await bookRepository.saveBooks(booksToSave)
        }

        let restoredRuleCount = options.syncRules ? restoreRulesAndConfig(bundle: bundle) : 0
        let totalSkipped = payload.initialSkippedCount + (options.syncProgress ? progressResult.skipped : 0)

        return WebDAVBackupSummary(
            bookCount: options.syncProgress ? progressResult.books : 0,
            dataSizeBytes: payload.totalBytes,
            backupDate: bundle.backupTime,
            ruleCount: restoredRuleCount,
            bookmarkCount: options.syncProgress ? progressResult.bookmarks : 0,
            bookFileCount: restoredBookFileCount,
            skippedBookCount: totalSkipped)
    }

    func restoreBookArchive(
        _ archive: WebDAVLocalBookArchive,
        localBooks: inout [Book],
        dirtyBookUrls: inout Set<String>,
        applyProgress: Bool) async throws -> String {
        let existing = WebDAVSyncHelper.findMatchingBook(
            name: archive.book.name,
            author: archive.book.author,
            bookUrl: archive.book.bookUrl,
            in: localBooks)
        let targetUrl = existing?.bookUrl ?? archive.book.bookUrl

        try await writeArchivedChapters(archive, targetBookUrl: targetUrl)

        var targetBook = resolveArchivedBookModel(
            archive: archive,
            existing: existing,
            applyProgress: applyProgress,
            targetUrl: targetUrl)

        if targetBook.totalChapterNum == 0 || !archive.chapters.isEmpty {
            targetBook.totalChapterNum = max(archive.chapters.count, targetBook.totalChapterNum)
        }
        if targetBook.latestChapterTitle == nil {
            targetBook.latestChapterTitle = archive.chapters.last?.title
        }

        upsertLocalBook(targetBook, in: &localBooks)
        dirtyBookUrls.insert(targetBook.bookUrl)
        return targetUrl
    }

    func resolveArchivedBookModel(
        archive: WebDAVLocalBookArchive,
        existing: Book?,
        applyProgress: Bool,
        targetUrl: String) -> Book {
        var targetBook: Book
        if let existing {
            targetBook = applyProgress
                ? WebDAVSyncHelper.mergeRemoteProgress(remote: archive.book, into: existing, preferRemote: true)
                : existing
        } else {
            targetBook = archive.book
            if !applyProgress {
                targetBook.durChapterIndex = 0
                targetBook.durChapterPos = 0
                targetBook.durChapterTitle = archive.chapters.first?.title
                targetBook.durChapterTime = 0
            }
        }
        if targetBook.coverUrl == nil || targetBook.coverUrl?.hasPrefix("file://") == true,
           let coverData = archive.coverImageData,
           let restoredCover = WebDAVSyncHelper.saveRestoredCoverData(
               coverData,
               fileExtension: archive.coverFileExtension,
               seed: targetUrl) {
            targetBook.coverUrl = restoredCover
        }
        return targetBook
    }

    func writeArchivedChapters(
        _ archive: WebDAVLocalBookArchive,
        targetBookUrl: String) async throws {
        try? bookCacheRepository?.clearBookCache(bookUrl: targetBookUrl)
        BookCacheVersionRegistry.shared.bumpBook(bookUrl: targetBookUrl)

        let remappedChapters = archive.chapters.map { chapter in
            var copy = chapter
            if copy.bookUrl != targetBookUrl {
                if copy.url.hasPrefix(copy.bookUrl) {
                    copy.url = targetBookUrl + copy.url.dropFirst(copy.bookUrl.count)
                } else {
                    copy.url = "\(targetBookUrl)/\(copy.index)"
                }
            }
            copy.bookUrl = targetBookUrl
            copy.isCached = true
            return copy
        }
        if !remappedChapters.isEmpty {
            try await bookRepository.saveChapters(remappedChapters, for: targetBookUrl)
        }
        guard let cacheRepo = bookCacheRepository else { return }
        for item in archive.chapterContents {
            try cacheRepo.saveChapterContent(bookUrl: targetBookUrl, index: item.index, content: item.content)
        }
    }
}

private struct DownloadedArchivesBatch {
    let archives: [WebDAVLocalBookArchive]
    let bytes: Int
    let failedCount: Int
}

private struct DownloadedRestorePayload {
    let archives: [WebDAVLocalBookArchive]
    let remoteProgressItems: [WebDAVBookProgress]
    let totalBytes: Int
    let initialSkippedCount: Int
}
