import Foundation
import UIKit

// MARK: - 配置保存、WebDAV 进度同步与分页输入模型扩展

extension ReaderViewModel {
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
