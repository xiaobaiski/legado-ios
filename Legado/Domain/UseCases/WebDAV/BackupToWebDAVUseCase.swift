import CryptoKit
import Foundation

/// 备份至 WebDAV 云端存储用例（支持按进度/规则/本地书籍文件独立选择性同步）
public final class BackupToWebDAVUseCase: @unchecked Sendable {
    private let bookRepository: BookRepository
    private let bookmarkRepository: BookmarkRepository?
    private let bookCacheRepository: BookCacheRepository?
    private let bookGroupRepository: BookGroupRepository?
    private let webDAVClient: WebDAVClient
    private let replaceRuleStore: ReplaceRuleStore
    private let txtTocRuleStore: TxtTocRuleStore
    private let readRecordStore: ReadRecordStore
    private let readerConfigExporter: @Sendable () -> String?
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
        readerConfigExporter: @escaping @Sendable () -> String? = { ReaderConfigStore.exportJSON() },
        syncCoordinator: WebDAVSyncCoordinator = .shared) {
        self.bookRepository = bookRepository
        self.bookmarkRepository = bookmarkRepository
        self.bookCacheRepository = bookCacheRepository
        self.bookGroupRepository = bookGroupRepository
        self.webDAVClient = webDAVClient
        self.replaceRuleStore = replaceRuleStore
        self.txtTocRuleStore = txtTocRuleStore
        self.readRecordStore = readRecordStore
        self.readerConfigExporter = readerConfigExporter
        self.syncCoordinator = syncCoordinator
    }

    /// 生成完整备份数据包 Bundle
    public func generateBackupBundle() async throws -> WebDAVBackupBundle {
        let books = try await bookRepository.getBookshelf()
        let replaceRules = replaceRuleStore.loadRules()
        let txtTocRules = txtTocRuleStore.loadRules()
        let readRecords = readRecordStore.allRecordsSorted()
        let bookmarks = try await loadBookmarks()
        let groups = (try? await bookGroupRepository?.getGroups()) ?? []
        let configJson = readerConfigExporter()
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.4.3"

        return WebDAVBackupBundle(
            version: 2,
            backupTime: Date(),
            appVersion: appVersion,
            books: books,
            replaceRules: replaceRules,
            txtTocRules: txtTocRules,
            readRecords: readRecords,
            readerConfigJson: configJson,
            bookmarks: bookmarks,
            bookGroups: groups.isEmpty ? nil : groups)
    }

    /// 导出为 JSON 数据
    public func exportBackupJsonData(bundle: WebDAVBackupBundle) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(bundle)
    }

    /// 执行云端备份（默认使用配置中的同步选项）
    public func execute(config: WebDAVConfig) async throws -> WebDAVBackupSummary {
        try await execute(config: config, options: config.syncOptions)
    }

    /// 按指定选择项执行选择性云端备份
    public func execute(
        config: WebDAVConfig,
        options: WebDAVSyncOptions) async throws -> WebDAVBackupSummary {
        guard options.hasAnySelection else {
            throw WebDAVError.serverError(statusCode: 400, message: "请至少选择一项需要备份的内容")
        }

        return try await syncCoordinator.withExclusiveAccess(for: config) {
            try await executeSerialized(config: config, options: options)
        }
    }
}

// MARK: - Private Helpers

private extension BackupToWebDAVUseCase {
    func executeSerialized(
        config: WebDAVConfig,
        options: WebDAVSyncOptions) async throws -> WebDAVBackupSummary {
        try await webDAVClient.createDirectoryIfNeeded(config: config)

        let isFullBackup = options.syncProgress && options.syncRules && options.syncBookFiles
        let remoteBundle: WebDAVBackupBundle?
        if isFullBackup {
            remoteBundle = try? await fetchExistingRemoteBundle(config: config)
        } else {
            remoteBundle = try await fetchExistingRemoteBundle(config: config)
        }

        let localBooks = try await bookRepository.getBookshelf()
        let archiveOutcome = options.syncBookFiles
            ? try await uploadBookArchives(
                books: localBooks,
                existingEntries: remoteBundle?.bookFiles,
                config: config)
            : ArchiveUploadOutcome(
                entriesForBundle: [],
                uploadedCount: 0,
                skippedUnchangedCount: 0,
                uploadedBytes: 0)

        let bundle = try await buildMergedBundle(
            localBooks: localBooks,
            options: options,
            remoteBundle: remoteBundle,
            bookFileEntries: archiveOutcome.entriesForBundle)
        let data = try exportBackupJsonData(bundle: bundle)

        try await webDAVClient.upload(
            data: data,
            filename: "legado_backup.json",
            config: config,
            ensureDirectory: false)

        if options.syncProgress {
            try await uploadProgressSnapshot(books: localBooks, config: config)
        }
        if options.syncRules {
            try await uploadRulesSnapshot(bundle: bundle, config: config)
        }

        return makeSummary(
            bundle: bundle,
            options: options,
            jsonSize: data.count,
            archiveOutcome: archiveOutcome)
    }

    func loadBookmarks() async throws -> [Bookmark] {
        guard let bookmarkRepository else { return [] }
        return try await bookmarkRepository.getAllBookmarks()
    }

    func fetchExistingRemoteBundle(config: WebDAVConfig) async throws -> WebDAVBackupBundle? {
        let data: Data
        do {
            data = try await webDAVClient.download(filename: "legado_backup.json", config: config)
        } catch WebDAVError.notFound, WebDAVError.forbidden {
            return nil
        } catch let WebDAVError.serverError(statusCode, _) where statusCode == 409 {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(WebDAVBackupBundle.self, from: data) else {
            throw WebDAVError.serverError(statusCode: 500, message: "云端备份索引解析失败，已中止覆盖写入")
        }
        return decoded
    }

    func uploadProgressSnapshot(books: [Book], config: WebDAVConfig) async throws {
        var remoteItems: [WebDAVBookProgress] = []
        do {
            let remoteData = try await webDAVClient.download(filename: "reading_progress.json", config: config)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let existing = try? decoder.decode(WebDAVProgressBundle.self, from: remoteData) else {
                throw WebDAVError.serverError(statusCode: 500, message: "云端进度文件解析失败，已中止覆盖写入")
            }
            remoteItems = existing.items
        } catch WebDAVError.notFound, WebDAVError.forbidden {
            remoteItems = []
        } catch let WebDAVError.serverError(statusCode, _) where statusCode == 409 {
            remoteItems = []
        }
        let localItems = books.map(WebDAVBookProgress.init(from:))
        let merged = WebDAVSyncHelper.mergeProgressBundles(localItems: localItems, remoteItems: remoteItems)
        let bundle = WebDAVProgressBundle(updatedAt: Date(), items: merged)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(bundle)
        try await webDAVClient.upload(
            data: data,
            filename: "reading_progress.json",
            config: config,
            ensureDirectory: false)
    }

    func uploadRulesSnapshot(bundle: WebDAVBackupBundle, config: WebDAVConfig) async throws {
        let rulesBundle = WebDAVRulesBundle(
            updatedAt: bundle.backupTime,
            replaceRules: bundle.replaceRules,
            txtTocRules: bundle.txtTocRules ?? [],
            readerConfigJson: bundle.readerConfigJson)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(rulesBundle)
        try await webDAVClient.upload(
            data: data,
            filename: "rules_sync.json",
            config: config,
            ensureDirectory: false)
    }

    func buildMergedBundle(
        localBooks: [Book],
        options: WebDAVSyncOptions,
        remoteBundle: WebDAVBackupBundle?,
        bookFileEntries: [WebDAVBookFileEntry]) async throws -> WebDAVBackupBundle {
        let books = options.syncProgress ? localBooks : (remoteBundle?.books ?? [])
        let readRecords = options.syncProgress
            ? readRecordStore.allRecordsSorted()
            : remoteBundle?.readRecords
        let bookmarks = options.syncProgress
            ? try await loadBookmarks()
            : remoteBundle?.bookmarks
        let localGroups = options.syncProgress
            ? ((try? await bookGroupRepository?.getGroups()) ?? [])
            : []
        let bookGroups: [BookGroup]? = options.syncProgress
            ? (localGroups.isEmpty ? nil : localGroups)
            : remoteBundle?.bookGroups

        let replaceRules = options.syncRules
            ? replaceRuleStore.loadRules()
            : (remoteBundle?.replaceRules ?? [])
        let txtTocRules = options.syncRules
            ? txtTocRuleStore.loadRules()
            : remoteBundle?.txtTocRules
        let configJson = options.syncRules
            ? readerConfigExporter()
            : remoteBundle?.readerConfigJson

        let bookFiles = options.syncBookFiles
            ? mergeBookFileEntries(uploaded: bookFileEntries, existing: remoteBundle?.bookFiles)
            : remoteBundle?.bookFiles
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.4.3"

        return WebDAVBackupBundle(
            version: 2,
            backupTime: Date(),
            appVersion: appVersion,
            books: books,
            replaceRules: replaceRules,
            txtTocRules: txtTocRules,
            readRecords: readRecords,
            readerConfigJson: configJson,
            bookmarks: bookmarks,
            bookFiles: bookFiles,
            bookGroups: bookGroups)
    }

    func mergeBookFileEntries(
        uploaded: [WebDAVBookFileEntry],
        existing: [WebDAVBookFileEntry]?) -> [WebDAVBookFileEntry] {
        var map: [String: WebDAVBookFileEntry] = [:]
        for item in existing ?? [] {
            map[item.archiveFileName] = item
        }
        for item in uploaded {
            map[item.archiveFileName] = item
        }
        return map.values.sorted { $0.archiveFileName < $1.archiveFileName }
    }

    func uploadBookArchives(
        books: [Book],
        existingEntries: [WebDAVBookFileEntry]?,
        config: WebDAVConfig) async throws -> ArchiveUploadOutcome {
        let emptyOutcome = ArchiveUploadOutcome(
            entriesForBundle: [],
            uploadedCount: 0,
            skippedUnchangedCount: 0,
            uploadedBytes: 0)
        guard let cacheRepo = bookCacheRepository else {
            return emptyOutcome
        }
        let localBooks = books.filter { WebDAVSyncHelper.isLocalImportedBook($0) }
        guard !localBooks.isEmpty else {
            return emptyOutcome
        }

        try await webDAVClient.createDirectoryIfNeeded(subdirectories: ["books"], config: config)
        let existingByFile = Dictionary(
            (existingEntries ?? []).map { ($0.archiveFileName, $0) },
            uniquingKeysWith: { _, latest in latest })

        var entries: [WebDAVBookFileEntry] = []
        var uploadedCount = 0
        var skippedUnchanged = 0
        var totalBytes = 0

        for book in localBooks {
            try Task.checkCancellation()
            if let itemResult = try await processLocalBookArchive(
                book: book,
                cacheRepo: cacheRepo,
                existingByFile: existingByFile,
                config: config) {
                entries.append(itemResult.entry)
                if itemResult.uploadedBytes > 0 {
                    totalBytes += itemResult.uploadedBytes
                    uploadedCount += 1
                } else {
                    skippedUnchanged += 1
                }
            }
        }
        return ArchiveUploadOutcome(
            entriesForBundle: entries,
            uploadedCount: uploadedCount,
            skippedUnchangedCount: skippedUnchanged,
            uploadedBytes: totalBytes)
    }

    func processLocalBookArchive(
        book: Book,
        cacheRepo: BookCacheRepository,
        existingByFile: [String: WebDAVBookFileEntry],
        config: WebDAVConfig) async throws -> (entry: WebDAVBookFileEntry, uploadedBytes: Int)? {
        let chapters = try await bookRepository.getChapters(for: book.bookUrl)
        let archivedContents = collectArchivedChapters(
            bookUrl: book.bookUrl,
            chapters: chapters,
            cacheRepo: cacheRepo)
        guard !archivedContents.isEmpty else { return nil }

        let cover = WebDAVSyncHelper.loadLocalCoverData(from: book.coverUrl)
        let fileName = WebDAVSyncHelper.archiveFileName(
            name: book.name,
            author: book.author,
            bookUrl: book.bookUrl)
        let contentHash = computeArchiveFingerprint(
            book: book,
            chapters: chapters,
            archivedContents: archivedContents,
            coverData: cover?.data,
            coverExtension: cover?.ext)

        if let existingEntry = existingByFile[fileName],
           existingEntry.contentHash == contentHash,
           existingEntry.chapterCount == chapters.count {
            return (existingEntry, 0)
        }

        let compressed = try WebDAVLocalBookArchive(
            book: book,
            chapters: chapters,
            chapterContents: archivedContents,
            coverImageData: cover?.data,
            coverFileExtension: cover?.ext).compressedData()
        try await webDAVClient.upload(
            data: compressed,
            subdirectories: ["books"],
            filename: fileName,
            contentType: "application/octet-stream",
            config: config,
            ensureDirectory: false)

        let entry = WebDAVBookFileEntry(
            bookUrl: book.bookUrl,
            name: book.name,
            author: book.author,
            archiveFileName: fileName,
            chapterCount: chapters.count,
            updatedAt: Int64(Date().timeIntervalSince1970 * 1000),
            contentHash: contentHash)
        return (entry, compressed.count)
    }

    func computeArchiveFingerprint(
        book: Book,
        chapters: [Chapter],
        archivedContents: [WebDAVArchivedChapter],
        coverData: Data?,
        coverExtension: String?) -> String {
        var hasher = SHA256()
        for field in [book.name, book.author, book.intro ?? "", coverExtension ?? ""] {
            hasher.update(data: Data(field.utf8))
            hasher.update(data: Data([0x00]))
        }
        if let coverData {
            hasher.update(data: coverData)
        }
        hasher.update(data: Data([0x01]))
        for chapter in chapters {
            hasher.update(data: Data("\(chapter.index):\(chapter.title)\n".utf8))
        }
        hasher.update(data: Data([0x02]))
        for item in archivedContents {
            hasher.update(data: Data("\(item.index):\(item.content.utf8.count):".utf8))
            hasher.update(data: Data(item.content.utf8))
        }
        return hasher.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func collectArchivedChapters(
        bookUrl: String,
        chapters: [Chapter],
        cacheRepo: BookCacheRepository) -> [WebDAVArchivedChapter] {
        let cachedIndices = cacheRepo.getCachedChapterIndices(bookUrl: bookUrl)
        let targetIndices = chapters.isEmpty
            ? cachedIndices.sorted()
            : Array(Set(chapters.map(\.index)).union(cachedIndices)).sorted()

        var result: [WebDAVArchivedChapter] = []
        result.reserveCapacity(targetIndices.count)
        for index in targetIndices {
            if let text = cacheRepo.getCachedChapterContent(bookUrl: bookUrl, index: index), !text.isEmpty {
                result.append(WebDAVArchivedChapter(index: index, content: text))
            }
        }
        return result
    }

    func makeSummary(
        bundle: WebDAVBackupBundle,
        options: WebDAVSyncOptions,
        jsonSize: Int,
        archiveOutcome: ArchiveUploadOutcome) -> WebDAVBackupSummary {
        let totalRuleCount = options.syncRules
            ? bundle.replaceRules.count + (bundle.txtTocRules?.count ?? 0)
            : 0
        return WebDAVBackupSummary(
            bookCount: options.syncProgress ? bundle.books.count : 0,
            dataSizeBytes: jsonSize + archiveOutcome.uploadedBytes,
            backupDate: bundle.backupTime,
            ruleCount: totalRuleCount,
            bookmarkCount: options.syncProgress ? (bundle.bookmarks?.count ?? 0) : 0,
            bookFileCount: archiveOutcome.uploadedCount,
            skippedBookCount: archiveOutcome.skippedUnchangedCount)
    }
}

private struct ArchiveUploadOutcome {
    let entriesForBundle: [WebDAVBookFileEntry]
    let uploadedCount: Int
    let skippedUnchangedCount: Int
    let uploadedBytes: Int
}

/// 备份与恢复摘要信息
public struct WebDAVBackupSummary: Sendable, Equatable {
    public let bookCount: Int
    public let dataSizeBytes: Int
    public let backupDate: Date
    public let ruleCount: Int
    public let bookmarkCount: Int
    public let bookFileCount: Int
    public let skippedBookCount: Int

    public init(
        bookCount: Int,
        dataSizeBytes: Int,
        backupDate: Date,
        ruleCount: Int = 0,
        bookmarkCount: Int = 0,
        bookFileCount: Int = 0,
        skippedBookCount: Int = 0) {
        self.bookCount = bookCount
        self.dataSizeBytes = dataSizeBytes
        self.backupDate = backupDate
        self.ruleCount = ruleCount
        self.bookmarkCount = bookmarkCount
        self.bookFileCount = bookFileCount
        self.skippedBookCount = skippedBookCount
    }
}
