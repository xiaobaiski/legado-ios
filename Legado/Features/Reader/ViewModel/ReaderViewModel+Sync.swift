import Foundation
import UIKit

// MARK: - 阅读进度加载、WebDAV 实时同步、分页计算与配置持久扩展

extension ReaderViewModel {
    var currentScrollTargetOffset: Int {
        pendingRestoreOffset ?? state.currentPage?.textRange.location ?? state.book.durChapterPos
    }

    func handleUpdateScreenBounds(_ rect: CGRect) {
        guard state.screenBounds != rect, rect.width > 50 else { return }
        updateState { $0.screenBounds = rect }
        if state.isLoading {
            if !state.chapters.isEmpty {
                loadChapterContent(
                    chapterIndex: state.currentChapterIndex,
                    targetPageIndex: pendingTargetPageIndex ?? 0,
                    targetOffset: pendingRestoreOffset,
                    persistProgress: pendingRestoreOffset == nil && (pendingTargetPageIndex ?? 0) > 0)
            }
        } else if state.pages.isEmpty {
            if !state.chapters.isEmpty {
                loadChapterContent(
                    chapterIndex: state.currentChapterIndex,
                    targetPageIndex: pendingTargetPageIndex ?? 0,
                    targetOffset: pendingRestoreOffset,
                    persistProgress: false)
            }
        } else {
            repaginateCurrentChapter()
        }
    }

    func loadTocAndStartReading() {
        loadTocTask?.cancel()
        loadTocTask = Task { [weak self] in
            guard let self else { return }
            var book = self.state.book
            if self.explicitInitialChapterIndex == nil,
               let freshBook = try? await self.bookRepository.getBook(by: book.bookUrl) {
                book = freshBook
                self.pendingRestoreOffset = freshBook.durChapterPos > 0 ? freshBook.durChapterPos : nil
                self.updateState { state in
                    state.book = freshBook
                    state.currentChapterIndex = freshBook.durChapterIndex
                }
            }
            guard !Task.isCancelled else { return }

            let local = (try? await self.bookRepository.getChapters(for: book.bookUrl)) ?? []
            guard !Task.isCancelled else { return }

            var toc = local
            if toc.isEmpty {
                toc = (try? await self.getBookTocUseCase.execute(book: book)) ?? []
                guard !Task.isCancelled else { return }
            }

            if toc.isEmpty, book.isLocalFile,
               !self.getChapterContentUseCase.isChapterCached(bookUrl: book.bookUrl, index: 0) {
                let message = "本机未找到该本地书籍的正文文件，请在本机重新导入或开启 WebDAV「本地书籍文件」同步恢复"
                self.updateState { state in
                    state.isLoading = false
                    state.chapters = []
                    state.pages = []
                    state.toastMessage = message
                }
                self.emitEffect(.showToast(message))
                return
            }

            if toc.isEmpty {
                toc = [
                    Chapter(
                        url: "\(book.bookUrl)/0",
                        title: book.durChapterTitle ?? "第一章 宿命之始",
                        bookUrl: book.bookUrl,
                        index: 0),
                ]
            }

            let rawChapter = self.explicitInitialChapterIndex ?? book.durChapterIndex
            let clampedChapter = min(max(rawChapter, 0), max(toc.count - 1, 0))
            if clampedChapter != rawChapter {
                self.pendingRestoreOffset = nil
            }
            self.updateState { state in
                state.chapters = toc
                state.currentChapterIndex = clampedChapter
            }
            self.loadChapterContent(
                chapterIndex: clampedChapter,
                targetPageIndex: 0,
                targetOffset: self.pendingRestoreOffset,
                persistProgress: self.explicitInitialChapterIndex != nil)

            if self.explicitInitialChapterIndex == nil {
                self.startRealtimeProgressPull(for: book)
            }
        }
    }

    func startRealtimeProgressPull(for book: Book) {
        guard let realtimeSyncService else { return }
        let startGeneration = navigationGeneration
        remoteSyncTask?.cancel()
        remoteSyncTask = Task { [weak self] in
            guard let syncedBook = await realtimeSyncService.pullLatestProgressIfNeeded(for: book, force: true),
                  let self,
                  !Task.isCancelled,
                  self.navigationGeneration == startGeneration else {
                return
            }
            let totalChapters = max(self.state.chapters.count, 1)
            let targetIndex = min(max(syncedBook.durChapterIndex, 0), totalChapters - 1)
            let targetOffset = (targetIndex == syncedBook.durChapterIndex && syncedBook.durChapterPos > 0)
                ? syncedBook.durChapterPos
                : nil
            let currentOffset = self.pendingRestoreOffset ?? self.state.currentPage?.textRange.location ?? 0
            if targetIndex == self.state.currentChapterIndex,
               abs((targetOffset ?? 0) - currentOffset) < 20 {
                self.updateState { $0.book = syncedBook }
                return
            }
            self.pendingRestoreOffset = targetOffset
            self.updateState { $0.book = syncedBook }
            self.loadChapterContent(
                chapterIndex: targetIndex,
                targetPageIndex: 0,
                targetOffset: targetOffset,
                persistProgress: false)
            let chapterLabel = syncedBook.durChapterTitle ?? "第 \(targetIndex + 1) 章"
            self.emitEffect(.showToast("已同步云端最新进度：\(chapterLabel)"))
        }
    }

    func repaginateCurrentChapter(debounceNanoseconds: UInt64 = 0) {
        if handleLoadingRepaginationIfNeeded() { return }
        guard let chapter = state.currentChapter else { return }
        clearCachedAdjacentPagesForRepagination()

        let currentOffset = pendingRestoreOffset ?? state.currentPage?.textRange.location ?? 0
        let chapterIndex = state.currentChapterIndex
        let bookOrigin = state.book.origin
        let configSnapshot = state.config
        let defaultBounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let layoutBounds = state.screenBounds.width > 50 ? state.screenBounds : defaultBounds
        let cacheKey = makeCacheKey(
            chapterIndex: chapterIndex,
            chapterUrl: chapter.url,
            bounds: layoutBounds,
            config: configSnapshot)
        let input = ChapterPaginationInput(
            engine: textLayoutEngine,
            chapterTitle: chapter.title,
            content: "",
            chapterIndex: chapterIndex,
            bounds: layoutBounds,
            config: configSnapshot,
            bookName: state.book.name,
            bookOrigin: bookOrigin)

        repaginateTask = Task { [weak self] in
            if debounceNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: debounceNanoseconds)
            }
            guard let self, !Task.isCancelled else { return }
            guard let content = try? await self.getChapterContentUseCase.execute(
                chapter: chapter,
                origin: bookOrigin),
                  !Task.isCancelled else {
                return
            }
            guard let entry = await Self.computePaginatedEntry(input.withContent(content)),
                  !Task.isCancelled else {
                return
            }
            self.applyRepaginatedEntry(
                entry,
                preservedOffset: currentOffset,
                cacheKey: cacheKey,
                bounds: layoutBounds,
                config: configSnapshot)
        }
    }

    private func handleLoadingRepaginationIfNeeded() -> Bool {
        guard state.isLoading else { return false }
        if !state.chapters.isEmpty {
            loadChapterContent(
                chapterIndex: state.currentChapterIndex,
                targetPageIndex: pendingTargetPageIndex ?? 0,
                targetOffset: pendingRestoreOffset,
                persistProgress: pendingRestoreOffset == nil && (pendingTargetPageIndex ?? 0) > 0)
        }
        return true
    }

    private func clearCachedAdjacentPagesForRepagination() {
        repaginateTask?.cancel()
        prepaginateTask?.cancel()
        paginatedChapterCache.removeAll()
        updateState {
            $0.prevChapterTailPage = nil
            $0.prevChapterPageCount = 0
            $0.nextChapterHeadPage = nil
            $0.nextChapterPageCount = 0
        }
    }

    private func applyRepaginatedEntry(
        _ entry: CachedChapterEntry,
        preservedOffset: Int,
        cacheKey: ChapterPaginationCacheKey,
        bounds: CGRect,
        config: ReaderConfig) {
        let chapterIndex = cacheKey.chapterIndex
        storeCachedEntry(entry, forKey: cacheKey)
        let preservedPage = Self.pageIndex(forOffset: preservedOffset, in: entry.pages)
        let previews = adjacentPreviews(around: chapterIndex, bounds: bounds, config: config)
        updateState { state in
            state.pages = entry.pages
            state.chapterFullText = entry.fullText
            state.currentPageIndex = preservedPage
            state.contentRevision += 1
            state.prevChapterTailPage = previews.prevTailPage
            state.prevChapterPageCount = previews.prevPageCount
            state.nextChapterHeadPage = previews.nextHeadPage
            state.nextChapterPageCount = previews.nextPageCount
        }
        if state.screenBounds.width > 50 {
            pendingRestoreOffset = nil
            pendingTargetPageIndex = nil
        }
        let newOffset = state.currentPage?.textRange.location ?? 0
        if newOffset != state.book.durChapterPos {
            saveReadingProgress(immediate: false)
        }
        warmNeighborPages()
        prepaginateAdjacentChapters(around: chapterIndex)
    }

    func applyLoadedPages(_ batch: LoadedPagesBatch) {
        let safePageIndex = Self.resolveTargetPageIndex(
            targetOffset: batch.targetOffset,
            targetPageIndex: batch.targetPageIndex,
            in: batch.pages)
        let defaultBounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let layoutBounds = state.screenBounds.width > 50 ? state.screenBounds : defaultBounds
        let previews = adjacentPreviews(around: batch.chapterIndex, bounds: layoutBounds, config: state.config)
        let shouldPersistNow = batch.persistProgress || (batch.hasRealBounds && state.book.durChapterTime == 0)

        var bookToPersist: Book?
        if shouldPersistNow, !batch.pages.isEmpty, state.chapters.indices.contains(batch.chapterIndex) {
            let chapter = state.chapters[batch.chapterIndex]
            let targetPos = safePageIndex < batch.pages.count ? batch.pages[safePageIndex].textRange.location : 0
            var updated = state.book
            updated.durChapterIndex = batch.chapterIndex
            updated.durChapterPos = targetPos
            updated.durChapterTitle = chapter.title
            updated.durChapterTime = Int64(Date().timeIntervalSince1970 * 1000)
            bookToPersist = updated
        }

        updateState { state in
            state.isLoading = false
            state.currentChapterIndex = batch.chapterIndex
            state.pages = batch.pages
            state.chapterFullText = batch.fullText
            state.currentPageIndex = safePageIndex
            state.contentRevision += 1
            state.prevChapterTailPage = previews.prevTailPage
            state.prevChapterPageCount = previews.prevPageCount
            state.nextChapterHeadPage = previews.nextHeadPage
            state.nextChapterPageCount = previews.nextPageCount
            if let bookToPersist {
                state.book = bookToPersist
            }
        }
        if batch.hasRealBounds && state.currentChapterIndex == batch.chapterIndex {
            pendingRestoreOffset = nil
            pendingTargetPageIndex = nil
        }
        if let bookToPersist {
            scheduleProgressPersistence(for: bookToPersist, immediate: true)
        }
        warmNeighborPages()
    }

    static func resolveTargetPageIndex(
        targetOffset: Int?,
        targetPageIndex: Int,
        in pages: [ReaderPage]) -> Int {
        if let offset = targetOffset {
            return pageIndex(forOffset: offset, in: pages)
        }
        return min(max(targetPageIndex, 0), max(pages.count - 1, 0))
    }

    func preloadNextChapterIfAvailable(after chapterIndex: Int, origin: String) {
        if chapterIndex + 1 < state.chapters.count {
            let nextChapter = state.chapters[chapterIndex + 1]
            getChapterContentUseCase.preload(chapter: nextChapter, origin: origin)
        }
    }

    static func pageIndex(forOffset offset: Int, in pages: [ReaderPage]) -> Int {
        guard !pages.isEmpty else { return 0 }
        if let exact = pages.firstIndex(where: { page in
            offset >= page.textRange.location &&
                offset < (page.textRange.location + max(page.textRange.length, 1))
        }) {
            return exact
        }
        if let last = pages.last, offset >= last.textRange.location {
            return pages.count - 1
        }
        return 0
    }

    func handleSyncScrollOffset(_ offset: Int) {
        guard !state.pages.isEmpty, let chapter = state.currentChapter else { return }
        navigationGeneration += 1
        let clampedOffset = max(offset, 0)
        let pageIdx = Self.pageIndex(forOffset: clampedOffset, in: state.pages)
        var updated = state.book
        updated.durChapterIndex = state.currentChapterIndex
        updated.durChapterPos = clampedOffset
        updated.durChapterTitle = chapter.title
        updated.durChapterTime = Int64(Date().timeIntervalSince1970 * 1000)

        updateState {
            $0.currentPageIndex = pageIdx
            $0.book = updated
        }
        realtimeSyncService?.scheduleProgressPush(book: updated)

        scrollSaveTask?.cancel()
        let repository = bookRepository
        scrollSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let latestBook = self?.state.book else { return }
            try? await repository.saveBook(latestBook)
        }
    }

    func applyNewConfig(_ newConfig: ReaderConfig, triggerHaptic: Bool = false) {
        let oldConfig = state.config
        updateState { $0.config = newConfig }
        realtimeSyncService?.noteLocalRulesModified()

        if triggerHaptic {
            configSaveTask?.cancel()
            configSaveTask = nil
            ReaderConfigStore.save(newConfig)
            realtimeSyncService?.scheduleRulesPush()
        } else {
            configSaveTask?.cancel()
            let syncService = realtimeSyncService
            configSaveTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !Task.isCancelled else { return }
                ReaderConfigStore.save(self.state.config)
                syncService?.scheduleRulesPush()
            }
        }

        if newConfig.requiresRepagination(comparedTo: oldConfig) {
            repaginateCurrentChapter(debounceNanoseconds: triggerHaptic ? 0 : 45_000_000)
        }
        if triggerHaptic {
            emitHapticIfEnabled()
        }
    }

    func flushRealtimeProgressSync() {
        if configSaveTask != nil {
            configSaveTask?.cancel()
            configSaveTask = nil
            ReaderConfigStore.save(state.config)
        }
        scrollSaveTask?.cancel()
        scrollSaveTask = nil
        progressSaveTask?.cancel()
        progressSaveTask = nil
        if !state.pages.isEmpty, state.currentChapter != nil {
            let repository = bookRepository
            let latestBook = state.book
            Task {
                try? await repository.saveBook(latestBook)
            }
        }
        realtimeSyncService?.flushPendingProgressPush()
        realtimeSyncService?.flushPendingRulesPush()
    }

    func emitHapticIfEnabled() {
        if state.config.isHapticEnabled {
            emitEffect(.hapticFeedback)
        }
    }

    func applyInChapterPageChange(to pageIndex: Int) {
        guard state.pages.indices.contains(pageIndex), let chapter = state.currentChapter else { return }
        var updated = state.book
        updated.durChapterIndex = state.currentChapterIndex
        updated.durChapterPos = state.pages[pageIndex].textRange.location
        updated.durChapterTitle = chapter.title
        updated.durChapterTime = Int64(Date().timeIntervalSince1970 * 1000)

        updateState {
            $0.currentPageIndex = pageIndex
            $0.book = updated
        }
        scheduleProgressPersistence(for: updated, immediate: false)
        warmNeighborPages()
    }

    func saveReadingProgress(immediate: Bool = true) {
        guard !state.pages.isEmpty, let chapter = state.currentChapter else { return }
        var updated = state.book
        updated.durChapterIndex = state.currentChapterIndex
        updated.durChapterPos = state.currentPage?.textRange.location ?? 0
        updated.durChapterTitle = chapter.title
        updated.durChapterTime = Int64(Date().timeIntervalSince1970 * 1000)

        updateState { $0.book = updated }
        scheduleProgressPersistence(for: updated, immediate: immediate)
    }

    func scheduleProgressPersistence(for book: Book, immediate: Bool) {
        scrollSaveTask?.cancel()
        scrollSaveTask = nil
        realtimeSyncService?.scheduleProgressPush(book: book)
        let repository = bookRepository

        if immediate {
            progressSaveTask?.cancel()
            progressSaveTask = nil
            Task {
                try? await repository.saveBook(book)
            }
            return
        }

        progressSaveTask?.cancel()
        progressSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, !Task.isCancelled else { return }
            let latestBook = self.state.book
            try? await repository.saveBook(latestBook)
        }
    }
}

struct ChapterPaginationInput: @unchecked Sendable {
    let engine: TextLayoutEngine
    let chapterTitle: String
    let content: String
    let chapterIndex: Int
    let bounds: CGRect
    let config: ReaderConfig
    let bookName: String
    let bookOrigin: String

    func withContent(_ newContent: String) -> ChapterPaginationInput {
        ChapterPaginationInput(
            engine: engine,
            chapterTitle: chapterTitle,
            content: newContent,
            chapterIndex: chapterIndex,
            bounds: bounds,
            config: config,
            bookName: bookName,
            bookOrigin: bookOrigin)
    }
}
