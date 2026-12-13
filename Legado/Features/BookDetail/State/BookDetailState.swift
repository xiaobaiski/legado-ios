import Foundation

/// 书籍详情页面状态
public struct BookDetailState: ViewState, Equatable, Sendable {
    /// 书籍领域对象
    public var book: Book
    /// 是否正在加载详情或目录
    public var isLoading: Bool
    /// 是否已在书架中
    public var isInBookshelf: Bool
    /// 章节目录列表
    public var chapters: [Chapter]
    /// 预计算与防抖后的展示目录列表（避免在 View body 中遍历 2000+ 章节）
    public var displayedChapters: [Chapter]
    /// 目录单调递增版本号（用于 O(1) 判定是否需要 reloadData）
    public var tocRevision: Int
    /// 目录抽屉是否弹出
    public var isTocPresented: Bool
    /// 目录是否倒序排列
    public var isReverseToc: Bool
    /// 目录搜索过滤关键字
    public var tocSearchText: String
    /// 本书关联书签列表
    public var bookmarks: [Bookmark]
    /// 错误提示
    public var errorMessage: String?

    public init(
        book: Book,
        isLoading: Bool = false,
        isInBookshelf: Bool = false,
        chapters: [Chapter] = [],
        displayedChapters: [Chapter]? = nil,
        tocRevision: Int = 0,
        isTocPresented: Bool = false,
        isReverseToc: Bool = false,
        tocSearchText: String = "",
        bookmarks: [Bookmark] = [],
        errorMessage: String? = nil) {
        self.book = book
        self.isLoading = isLoading
        self.isInBookshelf = isInBookshelf
        self.chapters = chapters
        self.displayedChapters = displayedChapters ?? Self.filterChapters(
            chapters,
            isReverse: isReverseToc,
            searchText: tocSearchText)
        self.tocRevision = tocRevision
        self.isTocPresented = isTocPresented
        self.isReverseToc = isReverseToc
        self.tocSearchText = tocSearchText
        self.bookmarks = bookmarks
        self.errorMessage = errorMessage
    }

    nonisolated public static func filterChapters(
        _ chapters: [Chapter],
        isReverse: Bool,
        searchText: String) -> [Chapter] {
        if !isReverse && searchText.isEmpty {
            return chapters
        }
        var list = isReverse ? Array(chapters.reversed()) : chapters
        if !searchText.isEmpty {
            list = list.filter { $0.title.localizedCaseInsensitiveContains(searchText) }
        }
        return list
    }
}
