import Foundation
import UIKit

/// 阅读器核心控制器 (MVI 架构)
@MainActor
public final class ReaderViewModel: BaseMVIViewModel<ReaderState, ReaderIntent, ReaderEffect> {
    let getChapterContentUseCase: GetChapterContentUseCase
    let getBookTocUseCase: GetBookTocUseCase
    let bookRepository: BookRepository
    let textLayoutEngine: TextLayoutEngine
    let getBookmarksUseCase: GetBookmarksUseCase?
    let saveBookmarkUseCase: SaveBookmarkUseCase?
    let deleteBookmarkUseCase: DeleteBookmarkUseCase?
    nonisolated(unsafe) var autoPageTask: Task<Void, Never>?
    nonisolated(unsafe) var loadChapterTask: Task<Void, Never>?
    nonisolated(unsafe) var repaginateTask: Task<Void, Never>?
    nonisolated(unsafe) var loadTocTask: Task<Void, Never>?
    nonisolated(unsafe) var remoteSyncTask: Task<Void, Never>?
    nonisolated(unsafe) var loadBookmarksTask: Task<Void, Never>?
    nonisolated(unsafe) var scrollSaveTask: Task<Void, Never>?
    nonisolated(unsafe) var prepaginateTask: Task<Void, Never>?
    nonisolated(unsafe) var configSaveTask: Task<Void, Never>?
    nonisolated(unsafe) var progressSaveTask: Task<Void, Never>?
    nonisolated(unsafe) var fontRefreshTask: Task<Void, Never>?
    nonisolated(unsafe) var warmPageTask: Task<Void, Never>?
    nonisolated(unsafe) var boundsDebounceTask: Task<Void, Never>?
    var paginatedChapterCache: [ChapterPaginationCacheKey: CachedChapterEntry] = [:]
    var rulesVersion = 0
    let realtimeSyncService: WebDAVRealtimeSyncService?
    let explicitInitialChapterIndex: Int?
    var pendingRestoreOffset: Int?
    var pendingTargetPageIndex: Int?
    var pendingLoadingChapterIndex: Int?
    var pendingCustomFontNameToCheck: String?
    var navigationGeneration = 0

    deinit {
        autoPageTask?.cancel()
        loadChapterTask?.cancel()
        repaginateTask?.cancel()
        loadTocTask?.cancel()
        remoteSyncTask?.cancel()
        loadBookmarksTask?.cancel()
        scrollSaveTask?.cancel()
        prepaginateTask?.cancel()
        configSaveTask?.cancel()
        progressSaveTask?.cancel()
        fontRefreshTask?.cancel()
        warmPageTask?.cancel()
        boundsDebounceTask?.cancel()
    }

    public init(
        book: Book,
        initialChapterIndex: Int? = nil,
        initialOffset: Int? = nil,
        showHUDInitially: Bool = false,
        getChapterContentUseCase: GetChapterContentUseCase,
        getBookTocUseCase: GetBookTocUseCase,
        bookRepository: BookRepository,
        textLayoutEngine: TextLayoutEngine = .shared,
        getBookmarksUseCase: GetBookmarksUseCase? = nil,
        saveBookmarkUseCase: SaveBookmarkUseCase? = nil,
        deleteBookmarkUseCase: DeleteBookmarkUseCase? = nil,
        realtimeSyncService: WebDAVRealtimeSyncService? = nil) {
        self.getChapterContentUseCase = getChapterContentUseCase
        self.getBookTocUseCase = getBookTocUseCase
        self.bookRepository = bookRepository
        self.textLayoutEngine = textLayoutEngine
        self.getBookmarksUseCase = getBookmarksUseCase
        self.saveBookmarkUseCase = saveBookmarkUseCase
        self.deleteBookmarkUseCase = deleteBookmarkUseCase
        self.realtimeSyncService = realtimeSyncService
        self.explicitInitialChapterIndex = initialChapterIndex

        let startChapter = initialChapterIndex ?? book.durChapterIndex
        let resolvedOffset: Int?
        if let initialOffset {
            resolvedOffset = initialOffset > 0 ? initialOffset : nil
        } else {
            let shouldRestoreOffset = (initialChapterIndex == nil || initialChapterIndex == book.durChapterIndex)
                && book.durChapterPos > 0
            resolvedOffset = shouldRestoreOffset ? book.durChapterPos : nil
        }
        self.pendingRestoreOffset = resolvedOffset
        let initialConfig = ReaderConfigStore.load()
        if let customName = initialConfig.customFontName,
           !customName.isEmpty,
           UIFont(name: customName, size: 16) == nil {
            self.pendingCustomFontNameToCheck = customName
        }

        super.init(initialState: ReaderState(
            book: book,
            currentChapterIndex: startChapter,
            config: initialConfig,
            isHUDVisible: showHUDInitially,
            isLoading: true,
            importedFonts: LocalFontManager.shared.cachedImportedFonts()))

        loadTocAndStartReading()
        loadBookmarks()
        if !LocalFontManager.shared.hasScannedStoredFonts {
            refreshImportedFontsAsync()
        }
    }

    override public func send(_ intent: ReaderIntent) {
        switch intent {
        case .loadChapter, .nextPage, .prevPage, .jumpToPage,
             .syncScrollOffset, .acknowledgeScrollRestore, .jumpToChapterAndOffset:
            handleNavigationIntent(intent)

        case .toggleHUD, .hideHUD, .openToc, .closeToc:
            handleHUDIntent(intent)

        case .openConfig, .closeConfig, .changeFontSize, .selectTheme, .selectPageTurnMode:
            handleConfigIntent(intent)

        case .updateConfig, .resetConfig, .openMoreSettings, .closeMoreSettings,
             .toggleAutoPage, .setAutoPageInterval, .importFonts, .selectCustomFont,
             .deleteImportedFont, .refreshImportedFonts, .repaginate,
             .saveQuickPurifyRule, .recordReadingSession:
            handleExtendedConfigIntent(intent)

        case let .updateScreenBounds(rect):
            handleUpdateScreenBounds(rect)

        case .toggleBookmark, .addBookmark, .deleteBookmark, .loadBookmarks:
            handleBookmarkIntent(intent)
        }
    }
}

private extension ReaderViewModel {
    func handleNavigationIntent(_ intent: ReaderIntent) {
        switch intent {
        case let .loadChapter(index):
            resetNavigationTracking(targetOffset: nil, targetPage: 0)
            loadChapterContent(chapterIndex: index, targetPageIndex: 0)

        case let .jumpToChapterAndOffset(chapterIndex, matchOffset):
            resetNavigationTracking(targetOffset: matchOffset, targetPage: nil)
            loadChapterContent(chapterIndex: chapterIndex, targetPageIndex: 0, targetOffset: matchOffset)

        case .nextPage:
            resetNavigationTracking(targetOffset: nil, targetPage: nil)
            handleNextPage()

        case .prevPage:
            resetNavigationTracking(targetOffset: nil, targetPage: nil)
            handlePrevPage()

        case let .jumpToPage(index):
            guard index >= 0, index < state.pages.count else { return }
            resetNavigationTracking(targetOffset: nil, targetPage: nil)
            applyInChapterPageChange(to: index)
            emitHapticIfEnabled()

        case let .syncScrollOffset(offset):
            handleSyncScrollOffset(offset)
            return

        case let .acknowledgeScrollRestore(chapterIndex, offset):
            handleAcknowledgeScrollRestore(chapterIndex: chapterIndex, offset: offset)
            return

        default:
            return
        }
        if state.isAutoPaging {
            restartAutoPageTimer()
        }
    }

    func resetNavigationTracking(targetOffset: Int?, targetPage: Int?) {
        navigationGeneration += 1
        pendingRestoreOffset = targetOffset
        pendingTargetPageIndex = targetPage
    }

    func handleHUDIntent(_ intent: ReaderIntent) {
        switch intent {
        case .toggleHUD:
            updateState { $0.isHUDVisible.toggle() }
            emitHapticIfEnabled()

        case .hideHUD:
            updateState {
                $0.isHUDVisible = false
                $0.isConfigSheetVisible = false
            }

        case .openToc:
            updateState {
                $0.isHUDVisible = false
                $0.isTocSheetVisible = true
            }
            emitHapticIfEnabled()

        case .closeToc:
            updateState { $0.isTocSheetVisible = false }

        default:
            break
        }
    }

    func handleConfigIntent(_ intent: ReaderIntent) {
        switch intent {
        case .openConfig:
            updateState { $0.isConfigSheetVisible = true }
            emitHapticIfEnabled()

        case .closeConfig:
            updateState { $0.isConfigSheetVisible = false }

        case let .changeFontSize(delta):
            let newSize = min(max(state.config.fontSize + delta, 12), 36)
            var newConfig = state.config
            newConfig.fontSize = newSize
            applyNewConfig(newConfig, triggerHaptic: true)

        case let .selectTheme(theme):
            var newConfig = state.config
            newConfig.applyTheme(theme)
            applyNewConfig(newConfig, triggerHaptic: true)

        case let .selectPageTurnMode(mode):
            var newConfig = state.config
            newConfig.pageTurnMode = mode
            applyNewConfig(newConfig, triggerHaptic: true)

        default:
            break
        }
    }
}

extension ReaderViewModel {
    func loadChapterContent(
        chapterIndex: Int,
        targetPageIndex: Int,
        targetOffset: Int? = nil,
        persistProgress: Bool = true) {
        guard chapterIndex >= 0, chapterIndex < state.chapters.count else { return }

        loadChapterTask?.cancel()
        repaginateTask?.cancel()
        prepaginateTask?.cancel()
        boundsDebounceTask?.cancel()
        let chapter = state.chapters[chapterIndex]
        let bookOrigin = state.book.origin
        let bookName = state.book.name
        let configSnapshot = state.config
        let hasRealBounds = state.screenBounds.width > 50
        let defaultBounds = CGRect(x: 0, y: 0, width: 393, height: 852)
        let layoutBounds = hasRealBounds ? state.screenBounds : defaultBounds
        let cacheKey = makeCacheKey(
            chapterIndex: chapterIndex,
            chapterUrl: chapter.url,
            bounds: layoutBounds,
            config: configSnapshot)

        pendingLoadingChapterIndex = chapterIndex
        pendingRestoreOffset = targetOffset
        pendingTargetPageIndex = targetOffset == nil ? targetPageIndex : nil

        if let cached = paginatedChapterCache[cacheKey] {
            applyLoadedPages(LoadedPagesBatch(
                pages: cached.pages,
                fullText: cached.fullText,
                chapterIndex: chapterIndex,
                targetOffset: targetOffset,
                targetPageIndex: targetPageIndex,
                hasRealBounds: hasRealBounds,
                persistProgress: persistProgress))
            preloadNextChapterIfAvailable(after: chapterIndex, origin: bookOrigin)
            prepaginateAdjacentChapters(around: chapterIndex)
            return
        }

        updateState {
            $0.isLoading = true
            if $0.pages.isEmpty {
                $0.currentChapterIndex = chapterIndex
            }
        }

        startAsyncChapterLoad(ChapterLoadContext(
            chapter: chapter,
            chapterIndex: chapterIndex,
            bookOrigin: bookOrigin,
            bookName: bookName,
            configSnapshot: configSnapshot,
            layoutBounds: layoutBounds,
            hasRealBounds: hasRealBounds,
            cacheKey: cacheKey,
            targetOffset: targetOffset,
            targetPageIndex: targetPageIndex,
            persistProgress: persistProgress))
    }

    private func startAsyncChapterLoad(_ context: ChapterLoadContext) {
        let engine = textLayoutEngine
        loadChapterTask = Task { [weak self] in
            guard let self else { return }
            do {
                let content = try await self.getChapterContentUseCase.execute(
                    chapter: context.chapter,
                    origin: context.bookOrigin)
                guard !Task.isCancelled else { return }

                if self.handleMissingLocalChapterIfNeeded(chapter: context.chapter, content: content) {
                    return
                }

                let input = ChapterPaginationInput(
                    engine: engine,
                    chapterTitle: context.chapter.title,
                    content: content,
                    chapterIndex: context.chapterIndex,
                    bounds: context.layoutBounds,
                    config: context.configSnapshot,
                    bookName: context.bookName,
                    bookOrigin: context.bookOrigin)
                guard let entry = await Self.computePaginatedEntry(input), !Task.isCancelled else {
                    return
                }

                self.storeCachedEntry(entry, forKey: context.cacheKey)
                self.applyLoadedPages(LoadedPagesBatch(
                    pages: entry.pages,
                    fullText: entry.fullText,
                    chapterIndex: context.chapterIndex,
                    targetOffset: context.targetOffset,
                    targetPageIndex: context.targetPageIndex,
                    hasRealBounds: context.hasRealBounds,
                    persistProgress: context.persistProgress))
                self.preloadNextChapterIfAvailable(after: context.chapterIndex, origin: context.bookOrigin)
                self.prepaginateAdjacentChapters(around: context.chapterIndex)
            } catch {
                guard !Task.isCancelled else { return }
                self.pendingLoadingChapterIndex = nil
                self.pendingRestoreOffset = nil
                self.pendingTargetPageIndex = nil
                self.updateState { state in
                    state.isLoading = false
                    state.toastMessage = "加载章节失败: \(error.localizedDescription)"
                }
                self.emitEffect(.showToast("章节加载失败: \(error.localizedDescription)"))
            }
        }
    }

    func handleMissingLocalChapterIfNeeded(chapter: Chapter, content: String) -> Bool {
        guard state.book.isLocalFile,
              content.isEmpty,
              !chapter.isVolume,
              !getChapterContentUseCase.isChapterCached(bookUrl: chapter.bookUrl, index: chapter.index) else {
            return false
        }
        pendingLoadingChapterIndex = nil
        pendingRestoreOffset = nil
        pendingTargetPageIndex = nil
        let message = "本机缺失章节正文文件，请在本机重新导入或通过 WebDAV「本地书籍文件」同步恢复"
        updateState { state in
            state.isLoading = false
            state.currentChapterIndex = chapter.index
            state.pages = []
            state.chapterFullText = ""
            state.toastMessage = message
        }
        emitEffect(.showToast(message))
        return true
    }

    func handleNextPage() {
        let step = state.config.isDualPageActive(for: state.screenBounds) ? 2 : 1
        let alignedCurrent = step == 2 ? (state.currentPageIndex - state.currentPageIndex % 2) : state.currentPageIndex
        if alignedCurrent + step < state.pages.count {
            applyInChapterPageChange(to: alignedCurrent + step)
            emitHapticIfEnabled()
        } else if state.currentChapterIndex + 1 < state.chapters.count {
            let nextChapter = state.currentChapterIndex + 1
            guard !(state.isLoading && pendingLoadingChapterIndex == nextChapter) else { return }
            loadChapterContent(chapterIndex: nextChapter, targetPageIndex: 0)
            emitHapticIfEnabled()
        } else {
            emitEffect(.showToast("已经是最后一页了"))
        }
    }

    func handlePrevPage() {
        let step = state.config.isDualPageActive(for: state.screenBounds) ? 2 : 1
        let alignedCurrent = step == 2 ? (state.currentPageIndex - state.currentPageIndex % 2) : state.currentPageIndex
        if alignedCurrent - step >= 0 {
            applyInChapterPageChange(to: alignedCurrent - step)
            emitHapticIfEnabled()
        } else if alignedCurrent > 0 {
            applyInChapterPageChange(to: 0)
            emitHapticIfEnabled()
        } else if state.currentChapterIndex > 0 {
            let prevChapter = state.currentChapterIndex - 1
            guard !(state.isLoading && pendingLoadingChapterIndex == prevChapter) else { return }
            loadChapterContent(chapterIndex: prevChapter, targetPageIndex: Int.max)
            emitHapticIfEnabled()
        } else {
            emitEffect(.showToast("已经是第一页了"))
        }
    }
}

private struct ChapterLoadContext {
    let chapter: Chapter
    let chapterIndex: Int
    let bookOrigin: String
    let bookName: String
    let configSnapshot: ReaderConfig
    let layoutBounds: CGRect
    let hasRealBounds: Bool
    let cacheKey: ChapterPaginationCacheKey
    let targetOffset: Int?
    let targetPageIndex: Int
    let persistProgress: Bool
}
