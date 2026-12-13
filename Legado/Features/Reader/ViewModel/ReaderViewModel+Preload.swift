import Foundation
import UIKit

// MARK: - 邻章预分页缓存、CoreText 帧预热与异步字体刷新

extension ReaderViewModel {
    func makeCacheKey(
        chapterIndex: Int,
        chapterUrl: String,
        bounds: CGRect,
        config: ReaderConfig) -> ChapterPaginationCacheKey {
        ChapterPaginationCacheKey(
            chapterIndex: chapterIndex,
            chapterUrl: chapterUrl,
            rulesVersion: rulesVersion,
            boundsWidth: Int(bounds.width.rounded()),
            boundsHeight: Int(bounds.height.rounded()),
            paginationKey: config.paginationKey)
    }

    func storeCachedEntry(_ entry: CachedChapterEntry, forKey key: ChapterPaginationCacheKey) {
        paginatedChapterCache[key] = entry
        let anchorIndex = state.currentChapterIndex
        while paginatedChapterCache.count > 5 {
            if let farthestKey = paginatedChapterCache.keys.max(by: {
                abs($0.chapterIndex - anchorIndex) < abs($1.chapterIndex - anchorIndex)
            }) {
                paginatedChapterCache.removeValue(forKey: farthestKey)
            } else {
                break
            }
        }
    }

    func adjacentPreviews(
        around chapterIndex: Int,
        bounds: CGRect,
        config: ReaderConfig) -> AdjacentChapterPreviews {
        var prevTailPage: ReaderPage?
        var prevTailLeftPage: ReaderPage?
        var prevPageCount = 0
        if chapterIndex - 1 >= 0, state.chapters.indices.contains(chapterIndex - 1) {
            let prevChapter = state.chapters[chapterIndex - 1]
            let prevKey = makeCacheKey(
                chapterIndex: chapterIndex - 1,
                chapterUrl: prevChapter.url,
                bounds: bounds,
                config: config)
            if let cachedPrev = paginatedChapterCache[prevKey] {
                prevTailPage = cachedPrev.pages.last
                prevPageCount = cachedPrev.pages.count
                if prevPageCount >= 2 && prevPageCount % 2 == 0 {
                    prevTailLeftPage = cachedPrev.pages[prevPageCount - 2]
                }
            }
        }

        var nextHeadPage: ReaderPage?
        var nextSecondPage: ReaderPage?
        var nextPageCount = 0
        if chapterIndex + 1 < state.chapters.count {
            let nextChapter = state.chapters[chapterIndex + 1]
            let nextKey = makeCacheKey(
                chapterIndex: chapterIndex + 1,
                chapterUrl: nextChapter.url,
                bounds: bounds,
                config: config)
            if let cachedNext = paginatedChapterCache[nextKey] {
                nextHeadPage = cachedNext.pages.first
                nextPageCount = cachedNext.pages.count
                if nextPageCount >= 2 {
                    nextSecondPage = cachedNext.pages[1]
                }
            }
        }

        return AdjacentChapterPreviews(
            prevTailPage: prevTailPage,
            prevTailLeftPage: prevTailLeftPage,
            prevPageCount: prevPageCount,
            nextHeadPage: nextHeadPage,
            nextSecondPage: nextSecondPage,
            nextPageCount: nextPageCount)
    }

    func prepaginateAdjacentChapters(around chapterIndex: Int) {
        let targets = [chapterIndex + 1, chapterIndex - 1].filter { state.chapters.indices.contains($0) }
        guard !targets.isEmpty else { return }

        prepaginateTask?.cancel()
        let defaultBounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let layoutBounds = state.screenBounds.width > 50 ? state.screenBounds : defaultBounds
        let context = PrepaginateContext(
            anchorChapterIndex: chapterIndex,
            chapters: state.chapters,
            bookOrigin: state.book.origin,
            bookName: state.book.name,
            config: state.config,
            layoutBounds: layoutBounds,
            engine: textLayoutEngine)

        prepaginateTask = Task(priority: .utility) { [weak self] in
            for targetIndex in targets {
                guard let self, !Task.isCancelled else { return }
                await self.prepaginateSingleChapter(targetIndex, context: context)
            }
        }
    }

    private func prepaginateSingleChapter(_ targetIndex: Int, context: PrepaginateContext) async {
        let targetChapter = context.chapters[targetIndex]
        let targetKey = makeCacheKey(
            chapterIndex: targetIndex,
            chapterUrl: targetChapter.url,
            bounds: context.layoutBounds,
            config: context.config)
        guard paginatedChapterCache[targetKey] == nil else { return }

        guard let content = try? await getChapterContentUseCase.execute(
            chapter: targetChapter,
            origin: context.bookOrigin),
              !Task.isCancelled else {
            return
        }
        if state.book.isLocalFile, content.isEmpty, !targetChapter.isVolume,
           !getChapterContentUseCase.isChapterCached(bookUrl: targetChapter.bookUrl, index: targetIndex) {
            return
        }

        let input = ChapterPaginationInput(
            engine: context.engine,
            chapterTitle: targetChapter.title,
            content: content,
            chapterIndex: targetIndex,
            bounds: context.layoutBounds,
            config: context.config,
            bookName: context.bookName,
            bookOrigin: context.bookOrigin)
        guard let entry = await Self.computePaginatedEntry(input, priority: .utility),
              !Task.isCancelled else {
            return
        }

        storeCachedEntry(entry, forKey: targetKey)
        let boundaryPage = targetIndex > context.anchorChapterIndex ? entry.pages.first : entry.pages.last
        if let boundaryPage {
            let engine = context.engine
            let config = context.config
            Task.detached(priority: .utility) {
                engine.warmFramesetter(for: boundaryPage, config: config)
            }
        }
        if state.currentChapterIndex == context.anchorChapterIndex || state.screenBounds.width <= 50 {
            refreshAdjacentPreviewState(
                around: state.currentChapterIndex,
                bounds: context.layoutBounds,
                config: context.config)
        }
    }

    func refreshAdjacentPreviewState(around chapterIndex: Int, bounds: CGRect, config: ReaderConfig) {
        let previews = adjacentPreviews(around: chapterIndex, bounds: bounds, config: config)
        updateState { state in
            state.prevChapterTailPage = previews.prevTailPage
            state.prevChapterTailLeftPage = previews.prevTailLeftPage
            state.prevChapterPageCount = previews.prevPageCount
            state.nextChapterHeadPage = previews.nextHeadPage
            state.nextChapterSecondPage = previews.nextSecondPage
            state.nextChapterPageCount = previews.nextPageCount
        }
    }

    func warmNeighborPages() {
        warmPageTask?.cancel()
        let pages = state.pages
        let currentIdx = state.currentPageIndex
        let configSnapshot = state.config
        let engine = textLayoutEngine
        let candidates = [currentIdx + 1, currentIdx - 1]
            .filter { pages.indices.contains($0) }
            .map { pages[$0] }
        guard !candidates.isEmpty else { return }

        warmPageTask = Task.detached(priority: .utility) {
            for page in candidates {
                if Task.isCancelled { return }
                engine.warmFramesetter(for: page, config: configSnapshot)
            }
        }
    }

    func refreshImportedFontsAsync() {
        fontRefreshTask?.cancel()
        fontRefreshTask = Task(priority: .utility) { [weak self] in
            let fonts = await Task.detached(priority: .utility) {
                LocalFontManager.shared.listImportedFonts()
            }.value
            guard let self, !Task.isCancelled else { return }
            let fontsChanged = self.state.importedFonts != fonts
            if fontsChanged {
                self.updateState { $0.importedFonts = fonts }
            }
            if let customName = self.state.config.customFontName, !customName.isEmpty {
                let isPendingMatch = self.pendingCustomFontNameToCheck == customName
                let didDiscoverFont = fontsChanged && fonts.contains { $0.postScriptName == customName }
                if isPendingMatch || didDiscoverFont, UIFont(name: customName, size: 16) != nil {
                    self.pendingCustomFontNameToCheck = nil
                    self.paginatedChapterCache.removeAll()
                    self.textLayoutEngine.clearRenderCache()
                    if !self.state.pages.isEmpty || self.loadChapterTask != nil {
                        self.repaginateCurrentChapter()
                    }
                }
            }
        }
    }

    static func computePaginatedEntry(
        _ input: ChapterPaginationInput,
        priority: TaskPriority = .userInitiated) async -> CachedChapterEntry? {
        let cancelFlag = AtomicCancelFlag()
        return await withTaskCancellationHandler {
            await Task.detached(priority: priority) {
                let pages = input.engine.paginate(
                    chapterTitle: input.chapterTitle,
                    content: input.content,
                    chapterIndex: input.chapterIndex,
                    bounds: input.bounds,
                    config: input.config,
                    bookName: input.bookName,
                    bookOrigin: input.bookOrigin,
                    shouldCancel: { cancelFlag.isCancelled })
                guard !cancelFlag.isCancelled, !pages.isEmpty else { return nil }
                let fullText = pages.map(\.contentText).joined()
                return CachedChapterEntry(pages: pages, fullText: fullText)
            }.value
        } onCancel: {
            cancelFlag.cancel()
        }
    }
}

struct ChapterPaginationCacheKey: Hashable, Sendable {
    let chapterIndex: Int
    let chapterUrl: String
    let rulesVersion: Int
    let boundsWidth: Int
    let boundsHeight: Int
    let paginationKey: ReaderPaginationKey
}

struct CachedChapterEntry: Sendable {
    let pages: [ReaderPage]
    let fullText: String
}

struct LoadedPagesBatch {
    let pages: [ReaderPage]
    let fullText: String
    let chapterIndex: Int
    let targetOffset: Int?
    let targetPageIndex: Int
    let hasRealBounds: Bool
    let persistProgress: Bool
}

struct AdjacentChapterPreviews {
    let prevTailPage: ReaderPage?
    let prevTailLeftPage: ReaderPage?
    let prevPageCount: Int
    let nextHeadPage: ReaderPage?
    let nextSecondPage: ReaderPage?
    let nextPageCount: Int
}

private struct PrepaginateContext {
    let anchorChapterIndex: Int
    let chapters: [Chapter]
    let bookOrigin: String
    let bookName: String
    let config: ReaderConfig
    let layoutBounds: CGRect
    let engine: TextLayoutEngine
}

private final class AtomicCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
