import Foundation

/// 书籍详情视图模型 (MVI 架构状态中枢)
@MainActor
public final class BookDetailViewModel: BaseMVIViewModel<BookDetailState, BookDetailIntent, BookDetailEffect> {
    private let getBookDetailUseCase: GetBookDetailUseCase
    private let getBookTocUseCase: GetBookTocUseCase
    private let saveBookToShelfUseCase: SaveBookToShelfUseCase
    private let removeBookFromShelfUseCase: RemoveBookFromShelfUseCase
    private let bookRepository: BookRepository
    private let getBookmarksUseCase: GetBookmarksUseCase?
    private let deleteBookmarkUseCase: DeleteBookmarkUseCase?
    nonisolated(unsafe) private var detailLoadTask: Task<Void, Never>?
    nonisolated(unsafe) private var tocFilterTask: Task<Void, Never>?
    private var shelfToggleTask: Task<Void, Never>?
    private var isTogglingShelf = false

    public init(
        book: Book,
        getBookDetailUseCase: GetBookDetailUseCase,
        getBookTocUseCase: GetBookTocUseCase,
        saveBookToShelfUseCase: SaveBookToShelfUseCase,
        removeBookFromShelfUseCase: RemoveBookFromShelfUseCase,
        bookRepository: BookRepository,
        getBookmarksUseCase: GetBookmarksUseCase? = nil,
        deleteBookmarkUseCase: DeleteBookmarkUseCase? = nil) {
        self.getBookDetailUseCase = getBookDetailUseCase
        self.getBookTocUseCase = getBookTocUseCase
        self.saveBookToShelfUseCase = saveBookToShelfUseCase
        self.removeBookFromShelfUseCase = removeBookFromShelfUseCase
        self.bookRepository = bookRepository
        self.getBookmarksUseCase = getBookmarksUseCase
        self.deleteBookmarkUseCase = deleteBookmarkUseCase

        super.init(initialState: BookDetailState(book: book))

        send(.loadDetail)
    }

    deinit {
        detailLoadTask?.cancel()
        tocFilterTask?.cancel()
        // 有意不取消在途 shelfToggleTask，避免本地书籍移出书架并立即 dismiss 时删库/清缓存被中断
    }

    override public func send(_ intent: BookDetailIntent) {
        switch intent {
        case .loadDetail:
            loadBookDetailAndToc(forceRefresh: false)

        case .refreshDetail:
            loadBookDetailAndToc(forceRefresh: true)

        case .toggleBookshelf:
            toggleShelf()

        case .openToc, .closeToc, .toggleTocReverse, .updateTocSearch,
             .selectChapter, .selectBookmark, .deleteBookmark:
            handleTocIntent(intent)
        }
    }

    private func handleTocIntent(_ intent: BookDetailIntent) {
        switch intent {
        case .openToc:
            updateState { $0.isTocPresented = true }
            emitEffect(.hapticFeedback)

        case .closeToc:
            resetTocSearchAndClose()

        case .toggleTocReverse:
            toggleTocReverseOrder()

        case let .updateTocSearch(text):
            scheduleTocSearchFilter(text)

        case let .selectChapter(chapter):
            resetTocSearchAndClose()
            emitEffect(.navigateToReader(chapterIndex: chapter.index))

        case let .selectBookmark(bookmark):
            resetTocSearchAndClose()
            emitEffect(.navigateToBookmark(chapterIndex: bookmark.chapterIndex, offset: bookmark.chapterPos))

        case let .deleteBookmark(id):
            performDeleteBookmark(id: id)

        default:
            break
        }
    }

    private func resetTocSearchAndClose() {
        tocFilterTask?.cancel()
        let wasFiltered = !state.tocSearchText.isEmpty
        let chapters = state.chapters
        let isReverse = state.isReverseToc
        updateState { state in
            state.isTocPresented = false
            state.tocSearchText = ""
            if wasFiltered {
                state.displayedChapters = BookDetailState.filterChapters(
                    chapters,
                    isReverse: isReverse,
                    searchText: "")
                state.tocRevision &+= 1
            }
        }
    }

    private func toggleTocReverseOrder() {
        tocFilterTask?.cancel()
        let nextReverse = !state.isReverseToc
        let chapters = state.chapters
        let query = state.tocSearchText

        if query.isEmpty || chapters.count <= 400 {
            let filtered = BookDetailState.filterChapters(chapters, isReverse: nextReverse, searchText: query)
            updateState { state in
                state.isReverseToc = nextReverse
                state.displayedChapters = filtered
                state.tocRevision &+= 1
            }
            emitEffect(.hapticFeedback)
            return
        }

        updateState { $0.isReverseToc = nextReverse }
        emitEffect(.hapticFeedback)
        tocFilterTask = Task { [weak self] in
            let filtered = await Task.detached(priority: .userInitiated) {
                BookDetailState.filterChapters(chapters, isReverse: nextReverse, searchText: query)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.updateState { state in
                state.displayedChapters = filtered
                state.tocRevision &+= 1
            }
        }
    }

    private func scheduleTocSearchFilter(_ text: String) {
        updateState { $0.tocSearchText = text }
        tocFilterTask?.cancel()

        let chapters = state.chapters
        let isReverse = state.isReverseToc
        if text.isEmpty {
            let unfiltered = BookDetailState.filterChapters(chapters, isReverse: isReverse, searchText: "")
            updateState { state in
                state.displayedChapters = unfiltered
                state.tocRevision &+= 1
            }
            return
        }

        tocFilterTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            let filtered = await Task.detached(priority: .userInitiated) {
                BookDetailState.filterChapters(chapters, isReverse: isReverse, searchText: text)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.updateState { state in
                state.displayedChapters = filtered
                state.tocRevision &+= 1
            }
        }
    }

    private func performDeleteBookmark(id: String) {
        Task { [weak self] in
            guard let self else { return }
            try? await self.deleteBookmarkUseCase?.execute(id: id)
            let refreshed = await self.fetchBookmarks(for: self.state.book)
            self.updateState { $0.bookmarks = refreshed }
            self.emitEffect(.showToast("已移除书签"))
            self.emitEffect(.hapticFeedback)
        }
    }

    private func loadBookDetailAndToc(forceRefresh: Bool) {
        detailLoadTask?.cancel()
        updateState { $0.isLoading = true }

        detailLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let updatedBook = try await self.getBookDetailUseCase.execute(book: self.state.book)
                let toc = try await self.getBookTocUseCase.execute(book: updatedBook, forceRefresh: forceRefresh)
                let persistedBook = try? await self.bookRepository.getBook(by: updatedBook.bookUrl)
                let finalBook = persistedBook ?? updatedBook
                let inShelf = persistedBook != nil
                let bookmarks = await self.fetchBookmarks(for: finalBook)
                let isReverse = self.state.isReverseToc
                let query = self.state.tocSearchText
                let displayed = await Task.detached(priority: .userInitiated) {
                    BookDetailState.filterChapters(toc, isReverse: isReverse, searchText: query)
                }.value
                guard !Task.isCancelled else { return }

                self.updateState { state in
                    state.isLoading = false
                    state.book = finalBook
                    state.isInBookshelf = inShelf
                    state.chapters = toc
                    state.displayedChapters = displayed
                    state.tocRevision &+= 1
                    state.bookmarks = bookmarks
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.updateState { state in
                    state.isLoading = false
                    state.errorMessage = error.localizedDescription
                }
                self.emitEffect(.showToast("刷新详情失败: \(error.localizedDescription)"))
            }
        }
    }

    private func fetchBookmarks(for book: Book) async -> [Bookmark] {
        guard let getBookmarksUseCase else { return [] }
        return (try? await getBookmarksUseCase.execute(bookName: book.name, bookAuthor: book.author)) ?? []
    }

    private func toggleShelf() {
        guard !isTogglingShelf else { return }
        isTogglingShelf = true
        let bookSnapshot = state.book
        let currentlyInShelf = state.isInBookshelf
        let removeUseCase = removeBookFromShelfUseCase
        let saveUseCase = saveBookToShelfUseCase

        shelfToggleTask = Task { [weak self] in
            defer { self?.isTogglingShelf = false }
            do {
                if currentlyInShelf {
                    try await removeUseCase.execute(bookUrl: bookSnapshot.bookUrl)
                    guard let self else { return }
                    self.updateState { state in
                        state.isInBookshelf = false
                    }
                    self.emitEffect(.showToast("已从书架移除"))
                    self.emitEffect(.hapticFeedback)
                    self.emitEffect(.didRemoveFromShelf(shouldDismiss: bookSnapshot.isLocalFile))
                } else {
                    try await saveUseCase.execute(bookSnapshot)
                    guard let self else { return }
                    self.updateState { state in
                        state.isInBookshelf = true
                    }
                    self.emitEffect(.showToast("已成功加入书架"))
                    self.emitEffect(.hapticFeedback)
                    self.emitEffect(.didAddToShelf)
                }
            } catch {
                self?.emitEffect(.showToast("操作失败: \(error.localizedDescription)"))
            }
        }
    }
}
