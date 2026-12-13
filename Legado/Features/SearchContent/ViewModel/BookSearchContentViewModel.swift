import Foundation

/// 正文全文搜索状态中枢 (MVI ViewModel)
@MainActor
public final class BookSearchContentViewModel:
    BaseMVIViewModel<BookSearchContentState, BookSearchContentIntent, BookSearchContentEffect> {
    private static let maxMatchesLimit = 500
    private static let debounceNanoseconds: UInt64 = 280_000_000
    private static let batchFlushNanoseconds: UInt64 = 80_000_000
    private static let batchMaxBufferedCount = 24

    private let book: Book
    private let chapters: [Chapter]
    private let getChapterContentUseCase: GetChapterContentUseCase
    private let searchUseCase: SearchBookContentUseCase
    nonisolated(unsafe) private var searchTask: Task<Void, Never>?
    nonisolated(unsafe) private var batchFlushTask: Task<Void, Never>?
    private var pendingMatches: [BookSearchMatch] = []

    public init(
        book: Book,
        chapters: [Chapter],
        getChapterContentUseCase: GetChapterContentUseCase,
        searchUseCase: SearchBookContentUseCase = SearchBookContentUseCase()) {
        self.book = book
        self.chapters = chapters
        self.getChapterContentUseCase = getChapterContentUseCase
        self.searchUseCase = searchUseCase
        super.init(initialState: BookSearchContentState())
    }

    deinit {
        searchTask?.cancel()
        batchFlushTask?.cancel()
    }

    override public func send(_ intent: BookSearchContentIntent) {
        switch intent {
        case let .updateQuery(text):
            updateState { $0.query = text }
            debounceSearch(text)

        case .search:
            performSearch(state.query)

        case let .selectMatch(match):
            cancelActiveSearchTasks()
            updateState { $0.isSearching = false }
            emitEffect(.hapticFeedback)
            emitEffect(.jumpToChapter(chapterIndex: match.chapterIndex, matchOffset: match.matchOffset))
            emitEffect(.dismiss)

        case .clear:
            cancelActiveSearchTasks()
            updateState {
                $0.query = ""
                $0.matches = []
                $0.isSearching = false
                $0.isMatchLimitReached = false
            }
        }
    }

    private func cancelActiveSearchTasks() {
        searchTask?.cancel()
        searchTask = nil
        batchFlushTask?.cancel()
        batchFlushTask = nil
        pendingMatches.removeAll()
    }

    private func debounceSearch(_ text: String) {
        cancelActiveSearchTasks()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            updateState {
                $0.matches = []
                $0.isSearching = false
                $0.isMatchLimitReached = false
            }
            return
        }

        updateState {
            $0.isSearching = true
            $0.matches = []
            $0.isMatchLimitReached = false
        }
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.debounceNanoseconds)
            guard let self, !Task.isCancelled else { return }
            await self.executeSearch(keyword: trimmed)
        }
    }

    private func performSearch(_ keyword: String) {
        cancelActiveSearchTasks()
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            updateState {
                $0.matches = []
                $0.isSearching = false
                $0.isMatchLimitReached = false
            }
            return
        }

        updateState {
            $0.isSearching = true
            $0.matches = []
            $0.isMatchLimitReached = false
        }
        searchTask = Task { [weak self] in
            await self?.executeSearch(keyword: trimmed)
        }
    }

    private func executeSearch(keyword: String) async {
        var reachedLimit = false
        var lastFlushTime = CFAbsoluteTimeGetCurrent()

        for await match in searchUseCase.search(
            keyword: keyword,
            book: book,
            chapters: chapters,
            getChapterContentUseCase: getChapterContentUseCase) {
            if Task.isCancelled {
                pendingMatches.removeAll()
                return
            }
            if state.matches.count + pendingMatches.count >= Self.maxMatchesLimit {
                reachedLimit = true
                break
            }
            pendingMatches.append(match)
            let now = CFAbsoluteTimeGetCurrent()
            if pendingMatches.count >= Self.batchMaxBufferedCount || (now - lastFlushTime) >= 0.08 {
                flushPendingMatches()
                lastFlushTime = now
            } else {
                scheduleBatchFlushIfNeeded()
            }
        }

        batchFlushTask?.cancel()
        batchFlushTask = nil
        guard !Task.isCancelled else {
            pendingMatches.removeAll()
            return
        }

        let remaining = pendingMatches
        pendingMatches.removeAll()
        updateState { state in
            if !remaining.isEmpty {
                state.matches.append(contentsOf: remaining)
            }
            state.isSearching = false
            state.isMatchLimitReached = reachedLimit
        }
    }

    private func scheduleBatchFlushIfNeeded() {
        guard batchFlushTask == nil else { return }
        batchFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.batchFlushNanoseconds)
            guard let self else { return }
            self.batchFlushTask = nil
            guard !Task.isCancelled else { return }
            self.flushPendingMatches()
        }
    }

    private func flushPendingMatches() {
        batchFlushTask?.cancel()
        batchFlushTask = nil
        guard !pendingMatches.isEmpty else { return }
        let batch = pendingMatches
        pendingMatches.removeAll()
        updateState { state in
            state.matches.append(contentsOf: batch)
        }
    }
}
