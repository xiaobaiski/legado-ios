import Foundation
import UIKit

// MARK: - 阅读进度加载、WebDAV 实时同步、分页计算与配置持久扩展

extension ReaderViewModel {
    var currentScrollTargetOffset: Int {
        if let pendingRestoreOffset {
            return pendingRestoreOffset
        }
        if state.book.durChapterIndex == state.currentChapterIndex {
            return state.book.durChapterPos
        }
        return state.currentPage?.textRange.location ?? 0
    }

    private var isScrollPresentationActive: Bool {
        state.config.pageTurnMode == .scroll
            || (state.isAutoPaging && state.config.autoPageMode == .smoothScroll)
    }

    func handleUpdateScreenBounds(_ rect: CGRect) {
        guard state.screenBounds != rect, rect.width > 50 else { return }
        let hadRealBounds = state.screenBounds.width > 50
        updateState { $0.screenBounds = rect }
        if !hadRealBounds {
            performBoundsChangeRefresh()
            return
        }
        boundsDebounceTask?.cancel()
        boundsDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard let self, !Task.isCancelled else { return }
            self.performBoundsChangeRefresh()
        }
    }

    private func performBoundsChangeRefresh() {
        if state.isLoading {
            if !state.chapters.isEmpty {
                let targetChapter = pendingLoadingChapterIndex ?? state.currentChapterIndex
                loadChapterContent(
                    chapterIndex: targetChapter,
                    targetPageIndex: pendingTargetPageIndex ?? 0,
                    targetOffset: pendingRestoreOffset,
                    persistProgress: pendingRestoreOffset == nil && (pendingTargetPageIndex ?? 0) > 0)
            }
        } else if state.pages.isEmpty {
            if !state.chapters.isEmpty {
                let targetChapter = pendingLoadingChapterIndex ?? state.currentChapterIndex
                loadChapterContent(
                    chapterIndex: targetChapter,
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
            let book = await self.resolveStartupBook()
            guard !Task.isCancelled else { return }
            guard let toc = await self.resolveInitialToc(for: book), !Task.isCancelled else { return }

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

    private func resolveStartupBook() async -> Book {
        var book = state.book
        if explicitInitialChapterIndex == nil,
           let freshBook = try? await bookRepository.getBook(by: book.bookUrl) {
            book = freshBook
            pendingRestoreOffset = freshBook.durChapterPos > 0 ? freshBook.durChapterPos : nil
            updateState { state in
                state.book = freshBook
                state.currentChapterIndex = freshBook.durChapterIndex
            }
        }
        return book
    }

    private func resolveInitialToc(for book: Book) async -> [Chapter]? {
        let local = (try? await bookRepository.getChapters(for: book.bookUrl)) ?? []
        guard !Task.isCancelled else { return nil }

        var toc = local
        if toc.isEmpty {
            toc = (try? await getBookTocUseCase.execute(book: book)) ?? []
            guard !Task.isCancelled else { return nil }
        }
        if toc.isEmpty, book.isLocalFile,
           !getChapterContentUseCase.isChapterCached(bookUrl: book.bookUrl, index: 0) {
            let message = "本机未找到该本地书籍的正文文件，请在本机重新导入或开启 WebDAV「本地书籍文件」同步恢复"
            updateState { state in
                state.isLoading = false
                state.chapters = []
                state.pages = []
                state.toastMessage = message
            }
            emitEffect(.showToast(message))
            return nil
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
        return toc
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
        repaginateTask?.cancel()

        let currentOffset = pendingRestoreOffset ?? currentScrollTargetOffset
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
            let targetChapter = pendingLoadingChapterIndex ?? state.currentChapterIndex
            loadChapterContent(
                chapterIndex: targetChapter,
                targetPageIndex: pendingTargetPageIndex ?? 0,
                targetOffset: pendingRestoreOffset,
                persistProgress: pendingRestoreOffset == nil && (pendingTargetPageIndex ?? 0) > 0)
        }
        return true
    }

    private func applyRepaginatedEntry(
        _ entry: CachedChapterEntry,
        preservedOffset: Int,
        cacheKey: ChapterPaginationCacheKey,
        bounds: CGRect,
        config: ReaderConfig) {
        let chapterIndex = cacheKey.chapterIndex
        prepaginateTask?.cancel()
        paginatedChapterCache.removeAll()
        storeCachedEntry(entry, forKey: cacheKey)
        let preservedPage = Self.pageIndex(forOffset: preservedOffset, in: entry.pages)
        let previews = adjacentPreviews(around: chapterIndex, bounds: bounds, config: config)
        updateState { state in
            state.pages = entry.pages
            state.chapterFullText = entry.fullText
            state.currentPageIndex = preservedPage
            state.contentRevision += 1
            state.prevChapterTailPage = previews.prevTailPage
            state.prevChapterTailLeftPage = previews.prevTailLeftPage
            state.prevChapterPageCount = previews.prevPageCount
            state.nextChapterHeadPage = previews.nextHeadPage
            state.nextChapterSecondPage = previews.nextSecondPage
            state.nextChapterPageCount = previews.nextPageCount
        }
        if state.screenBounds.width > 50, !isScrollPresentationActive {
            pendingRestoreOffset = nil
            pendingTargetPageIndex = nil
        }
        if !isScrollPresentationActive {
            let newOffset = state.currentPage?.textRange.location ?? 0
            if newOffset != state.book.durChapterPos {
                saveReadingProgress(immediate: false)
            }
        }
        warmNeighborPages()
        prepaginateAdjacentChapters(around: chapterIndex)
    }

    func applyLoadedPages(_ batch: LoadedPagesBatch) {
        pendingLoadingChapterIndex = nil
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
            let fallbackPos = safePageIndex < batch.pages.count ? batch.pages[safePageIndex].textRange.location : 0
            let maxLen = max((batch.fullText as NSString).length - 1, 0)
            let targetPos = batch.targetOffset.map { min(max($0, 0), maxLen) } ?? fallbackPos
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
            state.scrollRestoreToken += 1
            state.prevChapterTailPage = previews.prevTailPage
            state.prevChapterTailLeftPage = previews.prevTailLeftPage
            state.prevChapterPageCount = previews.prevPageCount
            state.nextChapterHeadPage = previews.nextHeadPage
            state.nextChapterSecondPage = previews.nextSecondPage
            state.nextChapterPageCount = previews.nextPageCount
            if let bookToPersist {
                state.book = bookToPersist
            }
        }
        if batch.hasRealBounds && state.currentChapterIndex == batch.chapterIndex {
            pendingTargetPageIndex = nil
            if !isScrollPresentationActive {
                pendingRestoreOffset = nil
            }
        }
        if let bookToPersist {
            scheduleProgressPersistence(for: bookToPersist, immediate: true)
        }
        warmNeighborPages()
    }

    func handleAcknowledgeScrollRestore(chapterIndex: Int, offset: Int) {
        guard state.currentChapterIndex == chapterIndex else { return }
        if pendingRestoreOffset == nil || pendingRestoreOffset == offset {
            pendingRestoreOffset = nil
            pendingTargetPageIndex = nil
        }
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
        pendingRestoreOffset = nil
        pendingTargetPageIndex = nil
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
}
