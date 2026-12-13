import Foundation

/// 书架布局模式 (宫格封面 vs 详尽列表)
public enum BookshelfLayoutMode: String, CaseIterable, Codable, Sendable {
    case grid = "宫格"
    case list = "列表"

    public static let storageKey = "legado_bookshelf_layout_mode"
}

/// 书架排序方式
public enum BookshelfSortOrder: String, CaseIterable, Identifiable, Codable, Sendable {
    case recent = "最近阅读"
    case title = "书名排序"
    case progress = "阅读进度"

    public static let storageKey = "legado_bookshelf_sort_order"

    public var id: String {
        rawValue
    }
}

/// 书架模块单一不可变状态
public struct BookshelfState: ViewState, Equatable {
    private static let builtInGroups: Set<String> = ["全部", "在读", "未读", "完结"]

    public var isLoading: Bool
    public var books: [Book] {
        didSet {
            guard books != oldValue else { return }
            recentReadingBook = Self.computeRecentReadingBook(from: books)
            displayedBooks = Self.computeDisplayedBooks(
                books: books,
                selectedGroup: selectedGroup,
                searchText: searchText,
                sortOrder: sortOrder)
        }
    }

    public var selectedGroup: String {
        didSet {
            guard selectedGroup != oldValue else { return }
            displayedBooks = Self.computeDisplayedBooks(
                books: books,
                selectedGroup: selectedGroup,
                searchText: searchText,
                sortOrder: sortOrder)
        }
    }

    public var groups: [String] {
        didSet {
            guard groups != oldValue else { return }
            customGroupNames = Self.computeCustomGroupNames(groups: groups, customGroups: customGroups)
        }
    }

    public var customGroups: [BookGroup] {
        didSet {
            guard customGroups != oldValue else { return }
            customGroupNames = Self.computeCustomGroupNames(groups: groups, customGroups: customGroups)
        }
    }

    public var layoutMode: BookshelfLayoutMode
    public var sortOrder: BookshelfSortOrder {
        didSet {
            guard sortOrder != oldValue else { return }
            displayedBooks = Self.computeDisplayedBooks(
                books: books,
                selectedGroup: selectedGroup,
                searchText: searchText,
                sortOrder: sortOrder)
        }
    }

    public var isBatchMode: Bool
    public var selectedBookUrls: Set<String>
    public var isRefreshing: Bool
    public var isImporting: Bool
    public var searchText: String {
        didSet {
            guard searchText != oldValue else { return }
            displayedBooks = Self.computeDisplayedBooks(
                books: books,
                selectedGroup: selectedGroup,
                searchText: searchText,
                sortOrder: sortOrder)
        }
    }

    /// 预计算后的当前可见书架列表（仅在 books / selectedGroup / searchText / sortOrder 变化时更新）
    public private(set) var displayedBooks: [Book]
    /// 预计算的最近一次阅读书籍
    public private(set) var recentReadingBook: Book?
    /// 预计算的自定义分组名称列表（避免 cell contextMenu 每次渲染重复过滤）
    public private(set) var customGroupNames: [String]

    public init(
        isLoading: Bool = false,
        books: [Book] = [],
        selectedGroup: String = "全部",
        groups: [String] = ["全部", "在读", "未读", "完结"],
        customGroups: [BookGroup] = [],
        layoutMode: BookshelfLayoutMode = .grid,
        sortOrder: BookshelfSortOrder = .recent,
        isBatchMode: Bool = false,
        selectedBookUrls: Set<String> = [],
        isRefreshing: Bool = false,
        isImporting: Bool = false,
        searchText: String = "") {
        self.isLoading = isLoading
        self.books = books
        self.selectedGroup = selectedGroup
        self.groups = groups
        self.customGroups = customGroups
        self.layoutMode = layoutMode
        self.sortOrder = sortOrder
        self.isBatchMode = isBatchMode
        self.selectedBookUrls = selectedBookUrls
        self.isRefreshing = isRefreshing
        self.isImporting = isImporting
        self.searchText = searchText
        self.recentReadingBook = Self.computeRecentReadingBook(from: books)
        self.displayedBooks = Self.computeDisplayedBooks(
            books: books,
            selectedGroup: selectedGroup,
            searchText: searchText,
            sortOrder: sortOrder)
        self.customGroupNames = Self.computeCustomGroupNames(groups: groups, customGroups: customGroups)
    }

    /// 兼容既有调用与单测的只读属性，直接返回预计算结果
    public var filteredBooks: [Book] {
        displayedBooks
    }

    /// 当前可见书籍与已选集合的交集（防止跨分组/搜索词批量误删隐藏书籍）
    public var displayedSelectedBookUrls: Set<String> {
        guard !selectedBookUrls.isEmpty, !displayedBooks.isEmpty else { return [] }
        let visibleUrls = Set(displayedBooks.map(\.bookUrl))
        return selectedBookUrls.intersection(visibleUrls)
    }

    public var displayedSelectedCount: Int {
        guard !selectedBookUrls.isEmpty, !displayedBooks.isEmpty else { return 0 }
        return displayedBooks.reduce(into: 0) { count, book in
            if selectedBookUrls.contains(book.bookUrl) {
                count += 1
            }
        }
    }

    public var isAllDisplayedSelected: Bool {
        !displayedBooks.isEmpty && displayedBooks.allSatisfy { selectedBookUrls.contains($0.bookUrl) }
    }

    private static func computeCustomGroupNames(groups: [String], customGroups: [BookGroup]) -> [String] {
        if !customGroups.isEmpty {
            return customGroups.map(\.name)
        }
        return groups.filter { !builtInGroups.contains($0) }
    }

    private static func computeRecentReadingBook(from books: [Book]) -> Book? {
        let activelyRead = books.filter {
            $0.durChapterTime > 0 && ($0.durChapterIndex > 0 || $0.durChapterPos > 0)
        }
        if let latest = activelyRead.max(by: { $0.durChapterTime < $1.durChapterTime }) {
            return latest
        }
        return books
            .filter { $0.durChapterTime > 0 }
            .max { $0.durChapterTime < $1.durChapterTime }
    }

    private static func computeDisplayedBooks(
        books: [Book],
        selectedGroup: String,
        searchText: String,
        sortOrder: BookshelfSortOrder) -> [Book] {
        var list = filterByGroup(books, selectedGroup: selectedGroup)

        if !searchText.isEmpty {
            list = list.filter {
                $0.name.localizedCaseInsensitiveContains(searchText) ||
                    $0.author.localizedCaseInsensitiveContains(searchText)
            }
        }

        sortBooks(&list, by: sortOrder)
        return list
    }

    private static func filterByGroup(_ books: [Book], selectedGroup: String) -> [Book] {
        if selectedGroup == "在读" {
            return books.filter { $0.durChapterIndex > 0 || $0.durChapterPos > 0 }
        }
        if selectedGroup == "未读" {
            return books.filter { $0.durChapterIndex == 0 && $0.durChapterPos == 0 }
        }
        if selectedGroup == "完结" {
            return books.filter { $0.kind?.contains("完结") == true }
        }
        if selectedGroup != "全部" {
            return books.filter { $0.groupName == selectedGroup }
        }
        return books
    }

    private static func sortBooks(_ list: inout [Book], by sortOrder: BookshelfSortOrder) {
        switch sortOrder {
        case .recent:
            list.sort {
                if $0.durChapterTime != $1.durChapterTime {
                    return $0.durChapterTime > $1.durChapterTime
                }
                if $0.latestChapterTime != $1.latestChapterTime {
                    return $0.latestChapterTime > $1.latestChapterTime
                }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }

        case .title:
            list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        case .progress:
            list.sort { progressRatio($0) > progressRatio($1) }
        }
    }

    private static func progressRatio(_ book: Book) -> Double {
        let hasStarted = book.durChapterIndex > 0 || book.durChapterPos > 0
        guard book.totalChapterNum > 0 else {
            return hasStarted ? 0.01 : 0
        }
        return hasStarted ? Double(book.durChapterIndex + 1) / Double(book.totalChapterNum) : 0
    }
}
